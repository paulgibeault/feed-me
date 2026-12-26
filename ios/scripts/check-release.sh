#!/bin/bash
# Pre-submission check of what a Release build contains: no Debug-only code (self-tests, the tour, the store
# screenshots' driver, the widget views they draw) and none of the screenshots' made-up demo content; the widget's
# play/pause intents in the app; App Transport Security with no internet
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
markers=(FeedMeStoreShots FeedMeBundleTest FeedMeNativeTest FeedMeSelfTestImage FeedMeAuthCancelAfter
  "SELFTEST shots-done" "SELFTEST tour-done" "SELFTEST native-done" "SELFTEST bundle-done" "SELFTEST-AUTH client-done"
  "SELFTEST native-launch started unknown" "SELFTEST shot-error unknown native step"
  "_setResourceLoadStatisticsEnabled:" "SELFTEST tracking-prevention")  # WebKit SPI: Debug builds only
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

# The app's own code (its binary; a Debug build keeps it in FeedMe.debug.dylib), not its extensions'.
inapp() { cat "$1/FeedMe" "$1/FeedMe.debug.dylib" 2>/dev/null | grep -caF -- "$2" || true; }
# The widgets' views (Widgets/WidgetViews.swift) are compiled into the Debug app only, for its self-tests (#50).
for s in ListeningView ShowsGridView UnreadView; do
  [ "$(inapp "$DEBUG_APP" "$s")" -gt 0 ] || fail "positive control: the widget view $s isn't in the Debug app either"
  [ "$(inapp "$APP" "$s")" = 0 ] || fail "the Release app contains the widget view $s (Widgets/WidgetViews.swift is Debug-only in the app)"
done
# The widget's play/pause buttons run PlaybackIntents (WidgetsShared/PlaybackIntents.swift) in the app, not the widget:
# if the file leaves the app target, the buttons quietly do nothing. Its intents must be in the app and its App Intents
# metadata, and the file must stay in WidgetsShared/, which the app target compiles.
pi=0
for s in ResumePodcastIntent PausePodcastIntent PlayLatestEpisodeIntent; do
  [ "$(inapp "$APP" "$s")" -gt 0 ] && grep -rqaF -- "$s" "$APP/Metadata.appintents" || { fail "$s (PlaybackIntents.swift) isn't in the Release app"; pi=1; }
done
python3 - ios/FeedMe.xcodeproj/project.pbxproj <<'PY' || { fail "the FeedMe target doesn't compile WidgetsShared/ (PlaybackIntents.swift)"; pi=1; }
import re, sys
pbx = open(sys.argv[1]).read()
t = re.search(r'/\* FeedMe \*/ = \{\s*isa = PBXNativeTarget;.*?fileSystemSynchronizedGroups = \((.*?)\);', pbx, re.S)
sys.exit(0 if t and '/* WidgetsShared */' in t.group(1) else 1)
PY
[ -f ios/WidgetsShared/PlaybackIntents.swift ] || { fail "ios/WidgetsShared/PlaybackIntents.swift has moved"; pi=1; }
[ $pi = 0 ] && echo "ok: PlaybackIntents (the widget's play/pause) in the app target, binary and App Intents metadata; widget views Debug-only"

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
# the bundled page (#49): its files; every <script> of index.html one AppScheme nonces (a bare <script> or <script src=);
# and script-src the nonce alone, with no 'self' and no 'unsafe-inline'
WEB="$APP/web"
for f in index.html core.js pair.js hubs.js app.js app.css icon.svg; do [ -s "$WEB/$f" ] || fail "web/$f is missing from the app"; done
srcs=$(grep -o '<script src="[^"]*"' "$WEB/index.html" | sed 's/.*src="//; s/"$//' | tr '\n' ' ')
[ "$srcs" = "core.js pair.js hubs.js app.js " ] && echo "ok: index.html loads core.js, pair.js, hubs.js, app.js, in that order" || fail "index.html's script files: $srcs"
other=$(grep -o '<script[^>]*>' "$WEB/index.html" | grep -v -e '^<script>$' -e '^<script src="[a-z]*\.js">$' -e '^<script type="application/json"' || true)
[ -z "$other" ] && echo "ok: every script tag in index.html is one AppScheme nonces" || fail "script tags AppScheme won't nonce: $other"
grep -qF 'replacingOccurrences(of: "<script src=", with: "<script nonce=' ios/FeedMe/AppScheme.swift || fail "AppScheme.swift doesn't nonce <script src=…> tags"
csp=$(grep -o '"script-src [^"]*"' ios/FeedMe/AppScheme.swift || true)
if [ "$(grep -c . <<<"$csp")" = 1 ] && grep -q "^\"script-src 'nonce-[^ ]*'\"$" <<<"$csp" && ! grep -qiE "unsafe-inline|'self'" <<<"$csp"; then
  echo "ok: script-src is the nonce alone, no 'self', no 'unsafe-inline' ($csp)"
else fail "script-src isn't the nonce alone: ${csp:-not found}"; fi
echo "release checks: $([ $bad = 0 ] && echo 'all passed' || echo FAILED)"
exit $bad
