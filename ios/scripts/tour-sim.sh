#!/bin/bash
# Screenshots of the screens a new person (or App Review) sees, on a fresh install of the bundled page: first launch,
# list, article, full article, podcast episode and player, settings, add, an empty view, landscape. Driven by
# FeedMe/Tour.swift (-FeedMeTour YES); one run per appearance.
# Usage: ios/scripts/tour-sim.sh ["iPhone 16 Pro"] [out dir] [prefix]   (APPEARANCE=light|dark, NOBUILD=1 reuses the build,
# CHECKS=1 then logs the app-only checks as SELFTEST appcheck, CONTENT_SIZE=accessibility-extra-extra-extra-large or another
# `simctl ui content_size` value sets the text size first; the default is large, iOS's own default)
set -euo pipefail
cd "$(dirname "$0")/../.."
SIM=${1:-iPhone 16 Pro}
WORK=${WORK:-${TMPDIR:-/tmp}/feedme-tour}; mkdir -p "$WORK"
OUT=${2:-$WORK/shots}; PREFIX=${3:-tour}; mkdir -p "$OUT"
APP="$WORK/dd/Build/Products/Debug-iphonesimulator/FeedMe.app"

[ "${NOBUILD:-0}" = 1 ] || xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -destination "platform=iOS Simulator,name=$SIM" \
  -derivedDataPath "$WORK/dd" build -quiet
xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" -b >/dev/null
xcrun simctl ui "$SIM" appearance "${APPEARANCE:-light}"
xcrun simctl ui "$SIM" content_size "${CONTENT_SIZE:-large}"
xcrun simctl status_bar "$SIM" override --time 9:41 --batteryState charged --batteryLevel 100 --cellularBars 4 --wifiBars 3 2>/dev/null || true
xcrun simctl uninstall "$SIM" dev.garage.feedme 2>/dev/null || true
xcrun simctl install "$SIM" "$APP"

LOG="$WORK/tour-$PREFIX.log"
xcrun simctl launch --console-pty --terminate-running-process "$SIM" dev.garage.feedme -FeedMeTour YES -FeedMeAppCheck "$([ "${CHECKS:-0}" = 1 ] && echo YES || echo NO)" > "$LOG" 2>&1 &
L=$!
trap 'kill $L 2>/dev/null || true' EXIT
seen=""
for _ in $(seq 1 900); do
  for name in $(grep -o "SELFTEST tour [a-z0-9-]*" "$LOG" | awk '{print $3}'); do
    case " $seen " in *" $name "*) continue ;; esac
    seen="$seen $name"
    xcrun simctl io "$SIM" screenshot "$OUT/$PREFIX-$name.png" >/dev/null 2>&1 && echo "$OUT/$PREFIX-$name.png"
  done
  grep -q "SELFTEST tour-done" "$LOG" && break
  sleep 0.2
done
grep -o "SELFTEST tour-error.*" "$LOG" || true
grep -o "SELFTEST appcheck.*" "$LOG" || true
grep -q "SELFTEST tour-done" "$LOG" || { echo "tour did not finish; see $LOG"; exit 1; }
xcrun simctl terminate "$SIM" dev.garage.feedme 2>/dev/null || true
