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
HERDR_LAB_SESSION=$("$HERDR_LAB_HELPER" name gate5805) || exit 1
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
FM_AFK_INJECT_CLAUDE_LIVE=1 FM_AFK_LIVE_PREPROVISIONED=1 timeout 360 bash tests/fm-afk-inject-claude-live-e2e.test.sh > "$EV/diag-live-claude-e2e.log" 2>&1
live_rc=$?
printf 'live e2e exit=%s\n' "$live_rc"

[ "$live_rc" -eq 0 ]
