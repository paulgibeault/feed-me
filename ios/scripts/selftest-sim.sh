#!/bin/bash
# Build the app for the simulator, serve this checkout's index.html with serve.py, and run the native-audio
# self-test (FeedMe/SelfTest.swift). Prints the SELFTEST lines; exits non-zero if the run doesn't finish.
# Usage: ios/scripts/selftest-sim.sh ["iPhone 16 Pro"]
set -euo pipefail
cd "$(dirname "$0")/../.."
SIM=${1:-iPhone 16 Pro}
# WORK, APP_PORT and MEDIA_PORT can be set so several checkouts can run self-tests at once (on different simulators).
WORK=${WORK:-${TMPDIR:-/tmp}/feedme-selftest}; mkdir -p "$WORK/media"
APP_PORT=${APP_PORT:-8093}; MEDIA_PORT=${MEDIA_PORT:-8094}

# a ~2 minute spoken "episode"
[ -f "$WORK/media/episode.m4a" ] || say -r 160 --file-format=m4af --data-format=aac -o "$WORK/media/episode.m4a" \
  "$(for i in $(seq 1 25); do printf 'This is part %s of the Feed Me self test episode. ' "$i"; done)"

# a second episode, and an article page with a picture, for the auto-download / offline-saving step
[ -f "$WORK/media/episode2.m4a" ] || cp "$WORK/media/episode.m4a" "$WORK/media/episode2.m4a"
cp "$WORK/media/episode.m4a" "$WORK/media/audio-labelled-as-text.txt" # served as text/plain
cp ios/FeedMe/Assets.xcassets/AppIcon.appiconset/icon-1024.png "$WORK/media/pic.png"
{ echo "<!doctype html><html><head><title>Self-test article</title></head><body><article><h1>Self-test article</h1>"
  echo "<img src=\"http://127.0.0.1:$MEDIA_PORT/pic.png\" alt=\"\">"
  for i in 1 2 3 4; do echo "<p>Paragraph $i of the self-test article. It has enough words in it for the reader to treat it as the real text of a story rather than a teaser, which is what the offline saving step looks for.</p>"; done
  echo "</article></body></html>"; } > "$WORK/media/article.html"

python3 serve.py $APP_PORT >/dev/null 2>&1 & P1=$!
python3 ios/scripts/range_serve.py "$WORK/media" $MEDIA_PORT & P2=$!
trap 'kill $P1 $P2 2>/dev/null || true' EXIT

xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -destination "platform=iOS Simulator,name=$SIM" \
  -derivedDataPath "$WORK/dd" build -quiet
xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" -b >/dev/null
xcrun simctl install "$SIM" "$WORK/dd/Build/Products/Debug-iphonesimulator/FeedMe.app"
xcrun simctl terminate "$SIM" dev.garage.feedme 2>/dev/null || true

xcrun simctl launch --console-pty --terminate-running-process "$SIM" dev.garage.feedme \
  -FeedMeURL "http://localhost:$APP_PORT/index.html" -FeedMeSelfTest "http://127.0.0.1:$MEDIA_PORT/episode.m4a" \
  > "$WORK/console.log" 2>&1 &
L=$!
for _ in $(seq 1 150); do grep -q "SELFTEST done" "$WORK/console.log" && break; sleep 1; done
xcrun simctl io "$SIM" screenshot "$WORK/screen.png" >/dev/null 2>&1 || true
kill $L 2>/dev/null || true
grep -o "SELFTEST.*" "$WORK/console.log" || { echo "no SELFTEST output; see $WORK/console.log"; exit 1; }
grep -q "SELFTEST done" "$WORK/console.log" || { echo "self-test did not finish"; exit 1; }
echo "screenshot: $WORK/screen.png"
