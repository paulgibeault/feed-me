#!/bin/bash
# Pre-submission check of what a Release build contains: no Debug-only code (self-tests, the tour, the store
# screenshots' driver) and none of the screenshots' made-up demo content; App Transport Security with no internet
# exception; export compliance answered; the widgets and share extension embedded when FEEDME_EXTENSIONS=YES.
# Builds Release for the simulator (no signing needed), so it runs before enrolling too.
# Usage: ios/scripts/check-release.sh ["iPhone 16 Pro Max"]   (EXTENSIONS=NO checks the free team's build)
set -euo pipefail
cd "$(dirname "$0")/../.."
SIM=${1:-iPhone 16 Pro Max}
WORK=${WORK:-${TMPDIR:-/tmp}/feedme-release}; mkdir -p "$WORK"
EXTENSIONS=${EXTENSIONS:-YES}
UDID=$(xcrun simctl list devices available -j | python3 -c 'import json, sys; print(next(d["udid"] for r in json.load(sys.stdin)["devices"].values() for d in r if d["name"] == sys.argv[1]))' "$SIM")
xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -configuration Release -destination "id=$UDID" \
  -derivedDataPath "$WORK/dd" FEEDME_EXTENSIONS="$EXTENSIONS" build -quiet
APP="$WORK/dd/Build/Products/Release-iphonesimulator/FeedMe.app"

bad=0
fail() { echo "FAIL: $*"; bad=1; }
# Debug-only launch arguments and log markers (not in comments: the privacy manifest names one), and every name
# and title of the demo content
markers=(FeedMeStoreShots FeedMeTour FeedMeSelfTest FeedMeNativeTest FeedMeBundleTest FeedMeURL "SELFTEST" "shots.json")
while IFS= read -r s; do markers+=("$s"); done < <(python3 ios/scripts/store-demo.py --names)
found=0
for s in "${markers[@]}"; do
  if grep -rlaF --exclude=PrivacyInfo.xcprivacy -- "$s" "$APP" >/dev/null 2>&1; then fail "the Release app contains \"$s\": $(grep -rlaF --exclude=PrivacyInfo.xcprivacy -- "$s" "$APP" | head -3 | tr '\n' ' ')"; found=1; fi
done
[ $found = 0 ] && echo "ok: none of ${#markers[@]} Debug-only markers and demo-content strings in the Release app"

plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Info.plist" 2>/dev/null || echo "(none)"; }
[ "$(plist ITSAppUsesNonExemptEncryption)" = false ] && echo "ok: ITSAppUsesNonExemptEncryption = NO" || fail "ITSAppUsesNonExemptEncryption is not NO"
[ "$(plist NSAppTransportSecurity:NSAllowsArbitraryLoads)" = "(none)" ] && [ "$(plist NSAppTransportSecurity:NSAllowsLocalNetworking)" = true ] \
  && echo "ok: ATS allows local networking only" || fail "App Transport Security has an internet exception"
echo "version $(plist CFBundleShortVersionString) ($(plist CFBundleVersion)), bundle id $(plist CFBundleIdentifier)"
if [ "$EXTENSIONS" = YES ]; then
  for x in FeedMeWidgets FeedMeShare; do [ -d "$APP/PlugIns/$x.appex" ] && echo "ok: $x.appex embedded" || fail "$x.appex not embedded"; done
else
  [ ! -d "$APP/PlugIns" ] || [ -z "$(ls -A "$APP/PlugIns")" ] && echo "ok: no extensions (free team)" || fail "extensions embedded with FEEDME_EXTENSIONS=NO"
fi
for p in "$APP/PrivacyInfo.xcprivacy" "$APP"/PlugIns/*.appex/PrivacyInfo.xcprivacy; do
  [ -f "$p" ] || continue
  [ "$(/usr/libexec/PlistBuddy -c 'Print :NSPrivacyTracking' "$p")" = false ] && ! /usr/libexec/PlistBuddy -c 'Print :NSPrivacyCollectedDataTypes:0' "$p" >/dev/null 2>&1 \
    && echo "ok: ${p#"$APP"/}: no tracking, no data collected" || fail "$p declares tracking or collected data"
done
echo "release checks: $([ $bad = 0 ] && echo 'all passed' || echo FAILED)"
exit $bad
