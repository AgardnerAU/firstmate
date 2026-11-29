#!/usr/bin/env bash
# Gate-run lab driver: one guarded fm-lab-* Herdr session, live Claude e2e test,
# plus a live busy-target probe. Every Herdr call goes through bin/fm-herdr-lab.sh.
set -u
WT={run-worktree}
EV=~/.no-mistakes/evidence/01M8JHMPFJQCN0K415WET9938A
export FM_HERDR_LAB_FLEET_SESSION=fm-remote
export DISABLE_AUTOUPDATER=1
HERDR_LAB_HELPER=$WT/bin/fm-herdr-lab.sh
LAB_HOME_HELPER=$WT/bin/fm-lab-home.sh
export HERDR_LAB_HELPER
HERDR_LAB_SESSION=$("$HERDR_LAB_HELPER" name gate5805ev) || exit 1
export HERDR_LAB_SESSION
FM_HOME=$(mktemp -d /tmp/fm-gate-lab.XXXXXX) || exit 1
export FM_HOME
PROBE=$(mktemp -d /tmp/fm-gate-probe.XXXXXX) || exit 1
LAB_TMUX_DIR=
ORIGINAL_PATH=$PATH
cleanup() {
  rc=$?
  trap - EXIT
  socket="$LAB_TMUX_DIR/tmux-$(id -u)/default"
  if [ -n "$LAB_TMUX_DIR" ] && [ -S "$socket" ]; then tmux -S "$socket" kill-server || rc=1; fi
  PATH="$ORIGINAL_PATH" "$LAB_HOME_HELPER" teardown "$FM_HOME" || rc=1
  PATH="$ORIGINAL_PATH" "$HERDR_LAB_HELPER" teardown "$HERDR_LAB_SESSION" || rc=1
  rm -rf "$PROBE" "$FM_HOME"
  echo "teardown rc=$rc"
  exit "$rc"
}
trap cleanup EXIT
"$LAB_HOME_HELPER" create "$FM_HOME" >/dev/null || exit 1
LAB_TMUX_DIR=$("$LAB_HOME_HELPER" tmux-dir "$FM_HOME") || exit 1
export TMUX_TMPDIR="$LAB_TMUX_DIR"
"$HERDR_LAB_HELPER" provision "$HERDR_LAB_SESSION" || exit 1
printf 'session=%s\n' "$HERDR_LAB_SESSION"

cd "$WT"
live_rc=0
for i in 1 2; do
  FM_AFK_INJECT_CLAUDE_LIVE=1 FM_AFK_LIVE_PREPROVISIONED=1 timeout 240 bash tests/fm-afk-inject-claude-live-e2e.test.sh > "$EV/evidence-live-claude-e2e-$i.log" 2>&1
  r=$?; printf 'live e2e run %s exit=%s\n' "$i" "$r"; [ "$r" -eq 0 ] || live_rc=$r
done

# --- live busy-target probe -------------------------------------------------
lab() { env PATH="$ORIGINAL_PATH" "$HERDR_LAB_HELPER" run "$HERDR_LAB_SESSION" "$@"; }
mkdir -p "$PROBE/bin" "$PROBE/home/state" "$PROBE/project"
cat > "$PROBE/bin/herdr" <<EOF
#!/usr/bin/env bash
args=("\$@"); n=\${#args[@]}
if [ "\$n" -ge 2 ] && [ "\${args[\$((n-2))]}" = --session ]; then
  [ "\${args[\$((n-1))]}" = "$HERDR_LAB_SESSION" ] || exit 97
  args=("\${args[@]:0:\$((n-2))}")
else exit 98; fi
case "\${args[0]:-} \${args[1]:-}" in 'pane send-keys'|'pane send-text'|'pane run') printf '%s\n' "\${args[*]}" >> "$PROBE/sent.log" ;; esac
exec env PATH="$ORIGINAL_PATH" "$HERDR_LAB_HELPER" run "$HERDR_LAB_SESSION" "\${args[@]}"
EOF
chmod +x "$PROBE/bin/herdr"
busy_rc=1
ws=$(lab workspace create --cwd "$PROBE/project" --label busy-probe --no-focus) || { echo "probe: no workspace"; exit 1; }
pane=$(printf '%s' "$ws" | jq -er '.result.root_pane.pane_id') || exit 1
target="$HERDR_LAB_SESSION:$pane"
lab pane run "$pane" "FM_HOME='$PROBE/home' DISABLE_AUTOUPDATER=1 CLAUDE_CODE_ENABLE_PROMPT_SUGGESTION=false claude --dangerously-skip-permissions" >/dev/null
for _ in $(seq 1 60); do
  st=$(lab agent get "$pane" 2>/dev/null | jq -r '.result.agent.agent_status // empty')
  if [ "$st" = blocked ]; then
    screen=$(lab pane read "$pane" --source visible 2>/dev/null || true)
    case "$screen" in *'Yes, I trust this folder'*) lab pane send-keys "$pane" down enter >/dev/null ;; *'Allow external'*) lab pane send-keys "$pane" enter >/dev/null ;; esac
  fi
  case "$st" in idle|done) break ;; esac; sleep 1
done
echo "probe: claude initial status=$st"
lab pane run "$pane" "Use the Bash tool to run exactly: sleep 60 ; then reply ok" >/dev/null
for _ in $(seq 1 40); do
  st=$(lab agent get "$pane" 2>/dev/null | jq -r '.result.agent.agent_status // empty')
  [ "$st" = working ] && break; sleep 0.5
done
echo "probe: claude status before inject=$st"
sleep 3
lab pane read "$pane" --source visible > "$EV/evidence-busy-probe-screen-before.txt" 2>/dev/null || true
: > "$PROBE/sent.log"
touch "$PROBE/home/state/.afk"
out=$(cd "$WT" && PATH="$PROBE/bin:$ORIGINAL_PATH" FM_HOME="$PROBE/home" FM_STATE_OVERRIDE="$PROBE/home/state" \
  FM_DAEMON_PRIMARY_HARNESS=unknown FM_SUPERVISOR_BACKEND=herdr FM_SUPERVISOR_TARGET="$target" \
  LOG="$PROBE/daemon.log" bash -c '
  . bin/fm-supervise-daemon.sh
  fm_backend_source herdr || { echo "backend load failed"; exit 3; }
  echo "target_harness=$(fm_supervisor_target_harness "$FM_SUPERVISOR_TARGET" herdr)"
  if inject_msg "BUSYPROBE digest while busy" "$FM_STATE_OVERRIDE"; then echo "inject=delivered"; exit 1; fi
  echo "inject=refused failure=$INJECT_LAST_FAILURE"' 2>&1)
echo "$out"
lab pane read "$pane" --source visible > "$EV/evidence-busy-probe-screen-after.txt" 2>/dev/null || true
rec=$(find "$PROBE/home/state/operational-inbox" -type f 2>/dev/null | wc -l)
echo "probe: typed sends during inject=$(wc -l < "$PROBE/sent.log") records=$rec"
cp "$PROBE/daemon.log" "$EV/evidence-busy-probe-daemon.log" 2>/dev/null || true
case "$out" in *'inject=refused'*busy*) [ ! -s "$PROBE/sent.log" ] && ! grep -q BUSYPROBE "$EV/evidence-busy-probe-screen-after.txt" && busy_rc=0 ;; esac
echo "busy probe rc=$busy_rc"
[ "$live_rc" -eq 0 ] && [ "$busy_rc" -eq 0 ]
