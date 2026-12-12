#!/bin/bash
# Pre-submission check of what a Release build contains: no Debug-only code (self-tests, the tour, the store
# screenshots' driver) and none of the screenshots' made-up demo content; App Transport Security with no internet
# exception; export compliance answered; the widgets and share extension embedded. Builds Release (and Debug, for the
# positive control) for the simulator, so it needs no signing.
# The build uses FEEDME_EXTENSIONS from ios/Config/Base.xcconfig, as testflight.sh does, and fails unless it is YES:
# a build for review must have the extensions. EXTENSIONS=NO|YES overrides it, only for testing this script.
# Usage: ios/scripts/check-release.sh ["iPhone 16 Pro Max"]
set -euo pipefail
cd "$(dirname "$0")/../.."
SIM=${1:-iPhone 16 Pro Max}
WORK=${WORK:-${TMPDIR:-/tmp}/feedme-release}; mkdir -p "$WORK"
OVERRIDE=(); [ -n "${EXTENSIONS:-}" ] && OVERRIDE=(FEEDME_EXTENSIONS="$EXTENSIONS")
UDID=$(xcrun simctl list devices available -j | python3 -c 'import json, sys; print(next(d["udid"] for r in json.load(sys.stdin)["devices"].values() for d in r if d["name"] == sys.argv[1]))' "$SIM")
for c in Release Debug; do
  xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -configuration $c -destination "id=$UDID" \
    -derivedDataPath "$WORK/dd" ${OVERRIDE[@]+"${OVERRIDE[@]}"} build -quiet
done
APP="$WORK/dd/Build/Products/Release-iphonesimulator/FeedMe.app"
DEBUG_APP="$WORK/dd/Build/Products/Debug-iphonesimulator/FeedMe.app"
SETTINGS=$(xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -configuration Release -destination "id=$UDID" \
  ${OVERRIDE[@]+"${OVERRIDE[@]}"} -showBuildSettings 2>/dev/null)
EXT=$(awk '$1 == "FEEDME_EXTENSIONS" { print $3; exit }' <<<"$SETTINGS")

bad=0
fail() { echo "FAIL: $*"; bad=1; }
has() { { grep -rlaF --exclude=PrivacyInfo.xcprivacy -- "$1" "$2" 2>/dev/null || true; } | head -3 | tr '\n' ' '; }

# Debug-only launch arguments and log lines. Longer than 15 bytes: the optimizer stores shorter strings inline in
# the code, where grep can't see them. Each must be in the Debug build (else the check proves nothing).
markers=(FeedMeStoreShots FeedMeMigrationContinue FeedMeMigrationTimeout FeedMeSelfTestImage FeedMeAuthCancelAfter
  "SELFTEST shots-done" "SELFTEST tour-done" "SELFTEST native-done" "SELFTEST bundle-done" "SELFTEST-AUTH client-done"
  "SELFTEST pressing Continue without them" "SELFTEST native-launch started unknown" "SELFTEST shot-error unknown native step")
for s in "${markers[@]}"; do [ -n "$(has "$s" "$DEBUG_APP")" ] || fail "positive control: \"$s\" isn't in the Debug build either"; done
# every name and title of the screenshots' demo content (in neither build: the steps come from the demo server)
NAMES=$(python3 ios/scripts/store-demo.py --names) || { fail "store-demo.py --names failed"; NAMES=""; }
[ "$(grep -c . <<<"$NAMES")" -ge 20 ] || fail "store-demo.py --names printed $(grep -c . <<<"$NAMES") names (expected 20 or more)"
while IFS= read -r s; do [ -n "$s" ] && markers+=("$s"); done <<<"$NAMES"
found=0
for s in "${markers[@]}"; do
  f=$(has "$s" "$APP"); [ -z "$f" ] || { fail "the Release app contains \"$s\": $f"; found=1; }
done
[ $found = 0 ] && echo "ok: none of ${#markers[@]} Debug-only markers and demo-content strings in the Release app"

plist() { /usr/libexec/PlistBuddy -c "Print :$1" "$APP/Info.plist" 2>/dev/null || echo "(none)"; }
[ "$(plist ITSAppUsesNonExemptEncryption)" = false ] && echo "ok: ITSAppUsesNonExemptEncryption = NO" || fail "ITSAppUsesNonExemptEncryption is not NO"
[ "$(plist NSAppTransportSecurity:NSAllowsArbitraryLoads)" = "(none)" ] && [ "$(plist NSAppTransportSecurity:NSAllowsLocalNetworking)" = true ] \
  && echo "ok: ATS allows local networking only" || fail "App Transport Security has an internet exception"
echo "version $(plist CFBundleShortVersionString) ($(plist CFBundleVersion)), bundle id $(plist CFBundleIdentifier), FEEDME_EXTENSIONS = ${EXT:-?}${EXTENSIONS:+ (EXTENSIONS=$EXTENSIONS on the command line)}"
[ "$EXT" = YES ] || fail "FEEDME_EXTENSIONS is ${EXT:-not set}: set it to YES in ios/Config/Base.xcconfig before submitting"
for x in FeedMeWidgets FeedMeShare; do
  if [ -d "$APP/PlugIns/$x.appex" ]; then echo "ok: $x.appex embedded"; else fail "$x.appex not embedded"; fi
done
for p in "$APP/PrivacyInfo.xcprivacy" "$APP"/PlugIns/*.appex/PrivacyInfo.xcprivacy; do
  [ -f "$p" ] || continue
  [ "$(/usr/libexec/PlistBuddy -c 'Print :NSPrivacyTracking' "$p")" = false ] && ! /usr/libexec/PlistBuddy -c 'Print :NSPrivacyCollectedDataTypes:0' "$p" >/dev/null 2>&1 \
    && echo "ok: ${p#"$APP"/}: no tracking, no data collected" || fail "$p declares tracking or collected data"
done
echo "release checks: $([ $bad = 0 ] && echo 'all passed' || echo FAILED)"
exit $bad
