#!/bin/bash
# Accessibility audits in the simulator: FeedMeUITests (XCUITest, performAccessibilityAudit) walks a fresh install of
# the bundled page through the first-launch picker, add, list, article, podcast episode, player, settings, Feeds and renaming a folder, with
# local fixture feeds (served here, so no internet is needed), at the default text size and at the largest
# accessibility size. The app runs in its no-internet mode (FeedMe/OfflineGuard.swift: only loopback addresses are
# reachable; FEEDME_OFFLINE=0 turns that off). Prints the UITEST lines; exits non-zero if a test fails.
# Usage: ios/scripts/uitest-sim.sh ["iPhone 16 Pro"]   (SIZES="large" runs one size; WORK, MEDIA_PORT as in selftest-sim.sh)
set -euo pipefail
cd "$(dirname "$0")/../.."
SIM=${1:-iPhone 16 Pro}
# the simulator's id (a name or an id may be given; a name can belong to several simulators, on several iOS versions)
UDID=$(xcrun simctl list devices available -j | python3 -c 'import json, sys; a = sys.argv[1]; print(next(d["udid"] for r in json.load(sys.stdin)["devices"].values() for d in r if a in (d["name"], d["udid"])))' "$SIM")
# the app's bundle ID, from the project (not hard-coded), as in selftest-sim.sh; BUNDLE_ID overrides it
BUNDLE_ID=${BUNDLE_ID:-$(xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -showBuildSettings -json 2>/dev/null \
  | python3 -c 'import json, sys; print(next(t["buildSettings"]["PRODUCT_BUNDLE_IDENTIFIER"] for t in json.load(sys.stdin) if t["target"] == "FeedMe"))')} ||
  { echo "couldn't read PRODUCT_BUNDLE_IDENTIFIER (xcodebuild -showBuildSettings failed); set BUNDLE_ID" >&2; exit 1; }
WORK=${WORK:-${TMPDIR:-/tmp}/feedme-uitest}; FIX="$WORK/fixtures"; SHOTS="$WORK/shots"; mkdir -p "$FIX" "$SHOTS"
MEDIA_PORT=${MEDIA_PORT:-8099}
SIZES=${SIZES:-large accessibility-extra-extra-extra-large}
BASE="http://127.0.0.1:$MEDIA_PORT"

# fixtures: a feed of articles (one with a very long title), a podcast with two short spoken episodes, pictures
# spoken at volume 0 ([[volm 0]]): the same timing as speech, but silent, so a test run makes no sound.
# .silent marks a silent copy (an older run may have left an audible one)
[ -f "$FIX"/.silent ] || { rm -f "$FIX"/episode.m4a "$FIX"/episode2.m4a; say -r 170 --file-format=m4af --data-format=aac -o "$FIX/episode.m4a" \
  "[[volm 0]]$(for i in $(seq 1 30); do printf 'This is part %s of the Feed Me accessibility test episode. ' "$i"; done)" && touch "$FIX"/.silent; }
cp ios/FeedMe/Assets.xcassets/AppIcon.appiconset/icon-1024.png "$FIX/pic.png"
# fixed times, so the layout doesn't change with the clock: yesterday at 9:00 (the videos at 8:00 and 7:00), local
# time, as the app shows them ("Dec 21 at 9:00 AM"). Not a fixed day: the app drops items older than 30 days (keepDays).
# (Dates taken from the clock once moved the podcast's Play button under the reader bar at the largest text size, on
# a morning when "Dec 22 at 10:14 AM" wrapped onto one more line than "… 9:14 AM" had.)
day() { date -u -r "$(date -v-1d -v"$1"H -v0M -v0S +%s)" "+$2"; }
now=$(day 9 "%a, %d %b %Y %H:%M:%S GMT"); vid1=$(day 8 "%Y-%m-%dT%H:%M:%SZ"); vid2=$(day 7 "%Y-%m-%dT%H:%M:%SZ")
para="<p>This paragraph has enough words in it to read like the body of a real story, so the reader treats it as one and the list shows a snippet of it under the title.</p>"
{ echo "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>Fixture News</title><link>$BASE/</link><description>Local test feed</description>"
  echo "<item><title>A calm first article about reading</title><link>$BASE/a1.html</link><guid>fx-a1</guid><pubDate>$now</pubDate><description><![CDATA[<img src=\"$BASE/pic.png\" alt=\"The Feed Me icon\">$para$para$para]]></description></item>"
  echo "<item><title>A second article with a title that goes on and on, far longer than any editor would allow, to see how long titles wrap, are cut short and are read out in full by VoiceOver</title><link>$BASE/a2.html</link><guid>fx-a2</guid><pubDate>$now</pubDate><description><![CDATA[$para]]></description></item>"
  echo "<item><title>A third, short one</title><link>$BASE/a3.html</link><guid>fx-a3</guid><pubDate>$now</pubDate><description><![CDATA[$para$para]]></description></item>"
  echo "</channel></rss>"; } > "$FIX/feed.xml"
{ echo "<?xml version=\"1.0\"?><rss version=\"2.0\" xmlns:itunes=\"http://www.itunes.com/dtds/podcast-1.0.dtd\"><channel><title>Fixture Podcast</title><link>$BASE/</link><itunes:image href=\"$BASE/pic.png\"/>"
  for n in one two; do echo "<item><title>Episode $n of the fixture podcast</title><guid>fx-ep-$n</guid><pubDate>$now</pubDate><enclosure url=\"$BASE/episode.m4a\" type=\"audio/mp4\" length=\"100000\"/><itunes:duration>2:00</itunes:duration><description><![CDATA[<p>Show notes for episode $n. 0:10 The start. 1:00 The middle.</p>]]></description></item>"; done
  echo "</channel></rss>"; } > "$FIX/podcast.xml"
{ echo "<?xml version=\"1.0\"?><feed xmlns=\"http://www.w3.org/2005/Atom\" xmlns:yt=\"http://www.youtube.com/xml/schemas/2015\"><title>Fixture Videos</title><link href=\"$BASE/\"/>"
  echo "<entry><id>yt:video:dQw4w9WgXcQ</id><yt:videoId>dQw4w9WgXcQ</yt:videoId><title>First fixture video</title><link rel=\"alternate\" href=\"https://www.youtube.com/watch?v=dQw4w9WgXcQ\"/><published>$vid1</published><summary>Video notes for the fixture item. 0:10 The start. 1:30 The middle.</summary></entry>"
  echo "<entry><id>yt:video:M7lc1UVf-VE</id><yt:videoId>M7lc1UVf-VE</yt:videoId><title>Second fixture video</title><link rel=\"alternate\" href=\"https://www.youtube.com/watch?v=M7lc1UVf-VE\"/><published>$vid2</published><summary>Another video in the queue.</summary></entry>"
  echo "</feed>"; } > "$FIX/videos.xml"
cat > "$FIX/yt.html" <<'HTML'
<!doctype html><html lang="en"><head><meta charset="utf-8"><title>Video stub</title></head>
<body style="margin:0;background:#000"><script>
const APP = 'feedme-app://app';
let state = 5, t = Number(new URLSearchParams(location.search).get('start')) || 0;
const up = m => window.parent.postMessage({ feedme: 'yt', ...m }, APP);
addEventListener('message', e => {
  if (e.origin !== APP || e.data?.feedme !== 'yt') return;
  if (e.data.cmd === 'play') { state = 1; up({ type: 'state', state, t, d: 600 }); }
  else if (e.data.cmd === 'pause') { state = 2; up({ type: 'state', state, t, d: 600 }); }
  else if (e.data.cmd === 'seek' && Number.isFinite(e.data.t)) { t = e.data.t; up({ type: 'state', state, t, d: 600 }); }
});
up({ type: 'ready' });
</script></body></html>
HTML
for a in a1 a2 a3; do echo "<!doctype html><html><head><title>$a</title></head><body><article><h1>$a</h1>$para$para$para$para</article></body></html>" > "$FIX/$a.html"; done

python3 ios/scripts/range_serve.py "$FIX" "$MEDIA_PORT" & P=$!
# keep the Mac awake while the tests run: a Mac that slept mid-test froze the simulator for 16 s, and the tap in
# flight became a drag (a failure blamed on a label change, #83). caffeinate can't hold off a closed lid on battery,
# so a sleep is also reported at the end.
caffeinate -dimsu -w $$ & C=$!
STARTED=$(date '+%Y-%m-%d %H:%M:%S')
trap 'kill $P $C 2>/dev/null || true' EXIT

xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl ui "$UDID" content_size large
xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -destination "id=$UDID" \
  -derivedDataPath "$WORK/dd" build-for-testing -quiet
# simctl's names for the text sizes → UIKit's (the app is launched with the same size, so the test needn't wait on it)
category() {
  case $1 in
    large) echo UICTContentSizeCategoryL ;;
    extra-extra-extra-large) echo UICTContentSizeCategoryXXXL ;;
    accessibility-extra-extra-extra-large) echo UICTContentSizeCategoryAccessibilityXXXL ;;
    *) echo "$1" ;;
  esac
}
status=0
for size in $SIZES; do
  xcrun simctl uninstall "$UDID" "$BUNDLE_ID" 2>/dev/null || true # a fresh install: the first-launch picker
  cat_name=$(category "$size")
  xcrun simctl ui "$UDID" content_size "$size"
  echo "== $size"
  rm -rf "$WORK/result-$size.xcresult"
  TEST_RUNNER_FEEDME_OFFLINE="${FEEDME_OFFLINE:-1}" TEST_RUNNER_FEEDME_FIXTURES="$BASE" TEST_RUNNER_FEEDME_CONTENT_SIZE="$cat_name" TEST_RUNNER_FEEDME_SHOTS="$SHOTS" \
  TEST_RUNNER_FEEDME_SHOT_PREFIX="$size-" TEST_RUNNER_FEEDME_DUMP="${DUMP:-0}" xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe \
    -destination "id=$UDID" -derivedDataPath "$WORK/dd" -resultBundlePath "$WORK/result-$size.xcresult" \
    test-without-building > "$WORK/test-$size.log" 2>&1 || status=1
  grep -o "UITEST.*" "$WORK/test-$size.log" || true
  grep -E "error:|\*\* TEST" "$WORK/test-$size.log" | tail -8 || true
done
xcrun simctl ui "$UDID" content_size large
# a sleep during the run (the lid closed on battery) freezes the simulator mid-gesture: its results say little
slept=$(pmset -g log 2>/dev/null | awk -v s="$STARTED" 'substr($0, 1, 19) >= s && $4 == "Sleep"' | cut -c1-110 || true)
[ -z "$slept" ] || printf 'UITEST WARNING: the Mac slept during this run, so a failure may be the sleep and not the app:\n%s\n' "$slept"
echo "screenshots: $SHOTS; logs: $WORK/test-*.log"
exit $status
