#!/usr/bin/env bash
# Live driver: real fm-bearings-board.sh build in a disposable home (stub lavish-axi
# from tests/fm-bearings-board-render.test.sh make_home), then real headless Chromium.
# Usage: live-board-driver.sh <worktree> <evidence-dir> <chrome>
set -u
WT=$1; E=$2; CHROME=$3
. "$WT/tests/lib.sh"
BOARD="$ROOT/bin/fm-bearings-board.sh"
TMP_ROOT=$(fm_test_tmproot fm-live-board)
eval "$(sed -n '/^make_home() {/,/^}/p;/^require_listener_reached_poll() {/,/^}/p' "$WT/tests/fm-bearings-board-render.test.sh")"

run() { local home=$1; shift
  PATH="$home/fakebin:$PATH" FM_HOME="$home" FM_STATE_OVERRIDE="$home/state" FM_DATA_OVERRIDE="$home/data" \
    FM_PROCEVENT_CLAIM_ROOT="$home/procevent-claims" LAVISH_AXI_STATE_DIR="$home/lavish-state" "$BOARD" "$@"; }

GEN=$(date -u -d '-100 minutes' +%Y-%m-%dT%H:%M:%SZ)
home=$(make_home live); data="$home/payload.json"
jq -n --arg g "$GEN" '{schema:"fm-bearings-board.v1",home:"lab-home",generated:$g,prs_live:false,
 captains_call:[{key:"sample-decision-a",type:"decision",repo:"sample",title:"Adopt perishable-first admission?",about:"Decision card rendering from main",decide:"Adopt it?",
   options:[{value:"yes",label:"Adopt",hint:"recommended"},{value:"no",label:"Keep current"}],allow_freeform:true}],
 underway:[],landed:[],
 charted:[{id:"long-row",repo:"sample",title:("A very long Charted Next title that must wrap fully without clipping " * 3),reason:("long reason text " * 8),dispatchable:true}],
 charted_more:0}' > "$data"
echo "generated=$GEN  viewer TZ=Australia/Sydney now=$(TZ=Australia/Sydney date '+%Y-%m-%d %H:%M %Z')"
run "$home" build "$data"; echo "build rc=$?"
require_listener_reached_poll "$home"
cp "$home/.lavish/bearings-board.html" "$E/built-bearings-board.html"
for w in 1280:1000 500:1400; do
  TZ=Australia/Sydney "$CHROME" --headless=new --no-sandbox --disable-gpu --user-data-dir="$home/chrome" \
    --window-size=${w%:*},${w#*:} --screenshot="$E/board-${w%:*}.png" "file://$home/.lavish/bearings-board.html" >/dev/null 2>&1
done
echo "rendered freshness in DOM:"
TZ=Australia/Sydney "$CHROME" --headless=new --no-sandbox --disable-gpu --user-data-dir="$home/chrome" \
  --dump-dom "file://$home/.lavish/bearings-board.html" 2>/dev/null | grep -o '<p class="bb-freshness"[^>]*>[^<]*</p>' | head -1
echo "rendered decision card titles:"
TZ=Australia/Sydney "$CHROME" --headless=new --no-sandbox --disable-gpu --user-data-dir="$home/chrome" \
  --dump-dom "file://$home/.lavish/bearings-board.html" 2>/dev/null | grep -o 'Adopt perishable-first admission?' | head -1
echo "--- adversarial: zone-less generated timestamp"
home2=$(make_home bad)
jq '.generated="2026-08-26T10:00"' "$data" > "$home2/bad.json"
run "$home2" build "$home2/bad.json"; echo "bad build rc=$?"
[ -e "$home2/.lavish/bearings-board.html" ] && echo "board file written" || echo "no board file written"
