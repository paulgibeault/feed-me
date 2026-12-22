#!/bin/bash
# The App Store screenshots, from made-up demo content only (guideline 5.2: no publishers' names, logos or pictures).
# store-demo.py writes the demo feeds, pictures (store-art.swift), episodes (`say`) and steps; they're served on
# 127.0.0.1; a Debug build with the widgets on runs the steps (FeedMe/StoreShots.swift, -FeedMeStoreShots), and this
# script takes a screenshot at each, with a clean status bar (9:41, full battery and signal).
# Out: ios/build/store-shots/<size>/NN-name.png (git-ignored) and ios/build/store-shots/<size>/contact-sheet.png.
# Usage: ios/scripts/store-shots.sh ["iPhone 16 Pro Max"]   (NOBUILD=1 reuses the last build; DEMO_PORT, WORK)
#   On that simulator it uninstalls Feed Me (its data goes), sets light appearance and fakes the status bar for the
#   run; the appearance and status bar are put back on exit. Exits non-zero if a step fails or a screenshot is missing.
#   iPhone 16 Pro Max → 6.9" (1320 × 2868), the size App Store Connect requires; it scales those down for smaller phones.
set -euo pipefail
cd "$(dirname "$0")/../.."
SIM=${1:-iPhone 16 Pro Max}
WORK=${WORK:-${TMPDIR:-/tmp}/feedme-store}; mkdir -p "$WORK"
PORT=${DEMO_PORT:-8595}
BASE="http://127.0.0.1:$PORT/"
APP="$WORK/dd/Build/Products/Debug-iphonesimulator/FeedMe.app"

python3 ios/scripts/store-demo.py "$WORK/demo" "$BASE"
python3 ios/scripts/range_serve.py "$WORK/demo" "$PORT" & SRV=$!
L=""; UDID=""; LOOK=""
cleanup() {
  kill $SRV $L 2>/dev/null || true; wait $SRV 2>/dev/null || true
  if [ -n "$UDID" ]; then
    xcrun simctl status_bar "$UDID" clear 2>/dev/null || true
    [ -z "$LOOK" ] || xcrun simctl ui "$UDID" appearance "$LOOK" 2>/dev/null || true
  fi
}
trap cleanup EXIT

# by its id: a name alone means the newest iOS, and some simulators only have an older one
UDID=$(xcrun simctl list devices available -j | python3 -c 'import json, sys; print(next(d["udid"] for r in json.load(sys.stdin)["devices"].values() for d in r if d["name"] == sys.argv[1]))' "$SIM")
# the app's bundle ID, from the project (not hard-coded), as in selftest-sim.sh; BUNDLE_ID overrides it
BUNDLE_ID=${BUNDLE_ID:-$(xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -showBuildSettings -json 2>/dev/null \
  | python3 -c 'import json, sys; print(next(t["buildSettings"]["PRODUCT_BUNDLE_IDENTIFIER"] for t in json.load(sys.stdin) if t["target"] == "FeedMe"))')} ||
  { echo "couldn't read PRODUCT_BUNDLE_IDENTIFIER (xcodebuild -showBuildSettings failed); set BUNDLE_ID" >&2; exit 1; }
[ "${NOBUILD:-0}" = 1 ] || xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -destination "id=$UDID" \
  -derivedDataPath "$WORK/dd" FEEDME_EXTENSIONS=YES build -quiet
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
LOOK=$(xcrun simctl ui "$UDID" appearance 2>/dev/null || true); case "$LOOK" in light|dark) ;; *) LOOK="" ;; esac
xcrun simctl ui "$UDID" appearance light
xcrun simctl status_bar "$UDID" override --time 9:41 --dataNetwork wifi --wifiMode active --wifiBars 3 \
  --cellularMode active --cellularBars 4 --operatorName '' --batteryState discharging --batteryLevel 100
xcrun simctl uninstall "$UDID" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl install "$UDID" "$APP"

# the size class, from a first screenshot
xcrun simctl io "$UDID" screenshot "$WORK/probe.png" >/dev/null 2>&1
DIMS=$(sips -g pixelWidth -g pixelHeight "$WORK/probe.png" | awk '/pixelWidth/{w=$2} /pixelHeight/{h=$2} END{print w "x" h}')
case "$DIMS" in
  1320x2868|1290x2796|1260x2736) SIZE=6.9in ;; # all three are accepted in the 6.9" slot
  1284x2778|1242x2688) SIZE=6.5in ;;
  1242x2208) SIZE=5.5in ;;
  *) SIZE="other-$DIMS" ;;
esac
OUT=ios/build/store-shots/$SIZE; rm -rf "$OUT"; mkdir -p "$OUT"

LOG="$WORK/store-shots.log"
xcrun simctl launch --console-pty --terminate-running-process "$UDID" "$BUNDLE_ID" -FeedMeStoreShots "$BASE" > "$LOG" 2>&1 &
L=$!
seen=""
for _ in $(seq 1 1200); do
  for name in $(grep -o "SELFTEST shot [A-Za-z0-9-]*" "$LOG" | awk '{print $3}'); do
    case " $seen " in *" $name "*) continue ;; esac
    seen="$seen $name"
    xcrun simctl io "$UDID" screenshot "$OUT/$name.png" >/dev/null 2>&1 && echo "$OUT/$name.png"
  done
  grep -q "SELFTEST shots-done" "$LOG" && break
  sleep 0.2
done
grep -o "SELFTEST shot-log.*\|SELFTEST shot-error.*" "$LOG" || true
xcrun simctl terminate "$UDID" "$BUNDLE_ID" 2>/dev/null || true
grep -q "SELFTEST shots-done" "$LOG" || { echo "the steps did not finish; see $LOG"; exit 1; }
if grep -q "SELFTEST shot-error" "$LOG"; then echo "a step failed (shot-error above); see $LOG"; exit 1; fi

shopt -s nullglob; shots=("$OUT"/[0-9][0-9]-*.png)
WANT=$(python3 -c 'import json, sys; print(sum(1 for s in json.load(open(sys.argv[1])) if s.get("file")))' "$WORK/demo/shots.json")
[ ${#shots[@]} = "$WANT" ] || { echo "${#shots[@]} screenshots, but shots.json names $WANT; see $LOG"; exit 1; }
swift ios/scripts/store-art.swift sheet "$OUT/contact-sheet.png" "${shots[@]}"
bad=0
for f in "${shots[@]}"; do
  d=$(sips -g pixelWidth -g pixelHeight "$f" | awk '/pixelWidth/{w=$2} /pixelHeight/{h=$2} END{print w "x" h}')
  [ "$d" = "$DIMS" ] || { echo "wrong size: $f is $d"; bad=1; }
done
echo "${#shots[@]} screenshots, $DIMS ($SIZE): $OUT; contact sheet: $OUT/contact-sheet.png"
# for replacing the widgets composite with a real Home Screen by hand (docs/app-store.md, Part 2, section 7)
echo "for a real Home Screen: UDID=$UDID DEMO=\"$WORK/demo\" PORT=$PORT OUT=$OUT"
exit $bad
