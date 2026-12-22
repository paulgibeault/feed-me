#!/bin/bash
# Simulator check of the native features (FeedMe/Shortcuts.swift, FeedMe/NativeSelfTest.swift): Siri and Shortcuts
# intents (Add Feed, Open List, Play Latest Episode, Pause, Resume), feedme:// links opened through iOS,
# a link shared with "Add to Feed Me", the data the widgets show and their entries (the Listening widget before and
# after two hours without playback: the episode, then the shows; old stored snapshots; feedme://feed/<id>); then Play
# Latest and Resume as the app starts, before its page, Resume after an episode ended, and an episode the page has
# no article for; then the hardening checks (#43: size limits, bad numbers from the page, saved places). Draws the
# widgets to $WORK/widgets/*.png. Run by
# selftest-sim.sh at its end; also on its own. Exits non-zero if a check fails.
# First, on a new install, a feed added while the first-launch topics are open must not lose the topics.
# Usage: ios/scripts/nativetest-sim.sh ["iPhone 16 Pro"]   (EXTENSIONS=NO: the free team's build, no App Group)
set -euo pipefail
cd "$(dirname "$0")/../.."
SIM=${1:-iPhone 16 Pro}
WORK=${WORK:-${TMPDIR:-/tmp}/feedme-selftest}; MEDIA="$WORK/native-media"; mkdir -p "$MEDIA"
MEDIA_PORT=${MEDIA_PORT:-8094}; EXTENSIONS=${EXTENSIONS:-YES}
APP="$WORK/dd/Build/Products/Debug-iphonesimulator/FeedMe.app"

# spoken at volume 0 ([[volm 0]]): the same timing as speech, but silent, so a test run makes no sound.
# .silent marks a silent copy (an older run may have left an audible one)
[ -f "$MEDIA"/.silent ] || { rm -f "$MEDIA"/episode.m4a "$MEDIA"/episode2.m4a; say -r 160 --file-format=m4af --data-format=aac -o "$MEDIA/episode.m4a" \
  "[[volm 0]]$(for i in $(seq 1 25); do printf 'This is part %s of the Feed Me native features test episode. ' "$i"; done)" && touch "$MEDIA"/.silent; }
cp "$MEDIA/episode.m4a" "$MEDIA/episode2.m4a"
cp ios/FeedMe/Assets.xcassets/AppIcon.appiconset/icon-1024.png "$MEDIA/art.png"
# over the size limits (hardening phase): a 40 MB "video" and a 20 MB "picture", sparse, so they cost no disk
python3 -c 'import sys; [open(p, "wb").truncate(n) for p, n in ((sys.argv[1], 40 << 20), (sys.argv[2], 20 << 20))]' "$MEDIA/big.mp4" "$MEDIA/big.jpg"
# a podcast with two episodes, and a feed of articles to share
rss() { # rss <title> <items…>
  printf '<?xml version="1.0" encoding="UTF-8"?><rss version="2.0"><channel><title>%s</title><link>http://127.0.0.1:%s/</link><description>Self-test</description><image><url>http://127.0.0.1:%s/art.png</url></image>%s</channel></rss>\n' \
    "$1" "$MEDIA_PORT" "$MEDIA_PORT" "$2"
}
item() { # item <title> <guid> <hours ago> [enclosure file]
  local enc=""; [ -n "${4:-}" ] && enc="<enclosure url=\"http://127.0.0.1:$MEDIA_PORT/$4\" type=\"audio/mp4\" length=\"100000\"/>"
  printf '<item><title>%s</title><guid>%s</guid><link>http://127.0.0.1:%s/%s.html</link><pubDate>%s</pubDate><description>Self-test item</description>%s</item>' \
    "$1" "$2" "$MEDIA_PORT" "$2" "$(LC_ALL=C date -u -v-"$3"H '+%a, %d %b %Y %H:%M:%S GMT')" "$enc"
}
rss "Self-test podcast" "$(item 'Newest self-test episode' st-pod-2 1 episode2.m4a)$(item 'Older self-test episode' st-pod-1 30 episode.m4a)" > "$MEDIA/feed.xml"
rss "Self-test articles" "$(item 'A shared article' st-art-1 2)" > "$MEDIA/feed2.xml"

python3 ios/scripts/range_serve.py "$MEDIA" "$MEDIA_PORT" & P=$!
trap 'kill $P 2>/dev/null || true' EXIT

# by its id: a name alone means the newest iOS, and some simulators (iPhone 15 Pro here) only have an older one
UDID=$(xcrun simctl list devices available -j | python3 -c 'import json, sys; print(next(d["udid"] for r in json.load(sys.stdin)["devices"].values() for d in r if d["name"] == sys.argv[1]))' "$SIM")
# the app's bundle ID, from the project (selftest-sim.sh passes its own)
BUNDLE_ID=${BUNDLE_ID:-$(xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -showBuildSettings -json 2>/dev/null \
  | python3 -c 'import json, sys; print(next(t["buildSettings"]["PRODUCT_BUNDLE_IDENTIFIER"] for t in json.load(sys.stdin) if t["target"] == "FeedMe"))')}
xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -destination "id=$UDID" \
  -derivedDataPath "$WORK/dd" FEEDME_EXTENSIONS="$EXTENSIONS" build -quiet
xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" -b >/dev/null
xcrun simctl uninstall "$SIM" "$BUNDLE_ID" 2>/dev/null || true
xcrun simctl install "$SIM" "$APP"
: > "$WORK/native.log"

run() { # run <phase>: launch the bundled page with -FeedMeNativeTest <phase>
  local p=$1 log="$WORK/native-$1.log"
  xcrun simctl launch --console-pty --terminate-running-process "$SIM" "$BUNDLE_ID" -FeedMeNativeTest "$p" \
    -FeedMeNativeFeed "http://127.0.0.1:$MEDIA_PORT/feed.xml" > "$log" 2>&1 &
  local l=$!
  for _ in $(seq 1 150); do grep -q "SELFTEST native-done" "$log" && break; sleep 1; done
  [ "$p" = intents ] && xcrun simctl io "$SIM" screenshot "$WORK/native-screen.png" >/dev/null 2>&1 || true
  kill $l 2>/dev/null || true; xcrun simctl terminate "$SIM" "$BUNDLE_ID" 2>/dev/null || true
  grep -o "SELFTEST native-.*" "$log" | tee -a "$WORK/native.log" || true
}
run picker; run intents; run cold; run cold-resume; run cold-unknown; run hardening
# the widgets and the share extension, as iOS registered them from the installed app
PLUGINS=$(xcrun simctl spawn "$SIM" pluginkit -mA 2>/dev/null || true) # whole, not piped to grep -q (pipefail)
for x in widgets share; do
  if grep -q "$BUNDLE_ID.$x(" <<<"$PLUGINS"; then echo "SELFTEST native-plugin $x registered" | tee -a "$WORK/native.log"; fi
done

DATA=$(xcrun simctl get_app_container "$SIM" "$BUNDLE_ID" data)
rm -rf "$WORK/widgets"; cp -R "$DATA/Documents/widgets" "$WORK/widgets" 2>/dev/null && echo "widgets drawn: $WORK/widgets/" || true

python3 - "$WORK/native.log" "$EXTENSIONS" <<'PY'
import json, re, sys
log, ext = open(sys.argv[1]).read(), sys.argv[2] == 'YES'; bad = []
def get(step):
    m = re.search(r'SELFTEST native-' + re.escape(step) + r' (\{.*\})', log)
    return json.loads(m.group(1)) if m else {}
def check(ok, what):
    if not ok: bad.append(what)
add, snap, share = get('add'), get('snapshot'), get('share')
pk = get('picker'); pb, pa = pk.get('before', {}), pk.get('after', {})
ticked = pb.get('ticked', [])
check(pb.get('open') and pb.get('feeds') == 0 and len(ticked) > 0 and pa.get('mid', {}).get('open')
      and pa.get('mid', {}).get('feeds') == [pk.get('feed')] and not pa.get('open')
      and set(pa.get('feeds', [])) == set(ticked) | {pk.get('feed')},
      'new install: a feed added while the topics are open, then Follow, keeps the feed and adds the ticked topics')
newest, older = add.get('newest'), add.get('older')
check(add.get('subscribed') and add.get('title') == 'Self-test podcast' and add.get('episodes') == ['Newest self-test episode', 'Older self-test episode']
      and not add.get('dialogOpen') and add.get('view', {}).get('type') == 'feed', 'Add Feed: the page found the feed and subscribed')
check(snap.get('group') == ext, 'App Group present exactly when the extensions are on')
check(len(re.findall(r'native-plugin (widgets|share) registered', log)) == (2 if ext else 0), 'widget and share extensions registered exactly when on')
check(snap.get('unread') == add.get('unread') and snap.get('latest') == newest and snap.get('latestTitle') == 'Newest self-test episode'
      and 'Newest self-test episode' in snap.get('headlines', []), "the page's snapshot: unread count, headlines, newest episode")
check(snap.get('unreadEntry') == add.get('unread') and snap.get('unreadHeadlines', 0) >= 2, 'Unread widget entry')
check(snap.get('listeningEpisode') == newest and snap.get('listeningIsLatest') is True, 'Listening widget entry: the newest episode, nothing playing')
check(get('open-starred').get('view') == 'starred', 'Open List (Starred)')
check(get('link-unread').get('ok') and get('link-unread').get('filter') == 'unread', 'feedme://open/unread through iOS')
check(get('link-all').get('ok'), 'feedme://open/all shows everything (Unread only off)')
check(get('link-article').get('ok') and get('link-article').get('selected') == newest, 'feedme://article/<id> through iOS')
check(get('link-add').get('ok'), 'feedme://add fills in the Add dialog and waits')
def playing(step, paused):
    s = get(step); p, n = s.get('page', {}), s.get('native', {})
    return p.get('id') == newest and p.get('paused') is paused and n.get('paused') is paused and s.get('nativeKey') == newest
check(playing('play-latest', False), 'Play Latest Episode: plays natively, the page shows it')
check(playing('pause', True), 'Pause Podcast')
check(playing('resume', False), 'Resume Podcast')
ps = get('player-snapshot')
check(ps.get('id') == newest and ps.get('title') == 'Newest self-test episode' and ps.get('playing') is False and ps.get('position', 0) > 1
      and ps.get('entryEpisode') == newest and ps.get('entryIsLatest') is False, 'player snapshot and Listening entry after pause')
if ext:
    check(share.get('shared') is True and share.get('subscribed') and not share.get('dialogOpen'), 'shared link added when the app came to the front')
else:
    check(share.get('shared') is False and not share.get('subscribed'), 'no App Group: nothing kept for a share extension')
check(get('prepare-cold').get('playing') == older, "the page's own episode is the older one before the next launch")
check(re.search(r'native-launch played latest=true', log) and playing('cold', False),
      'Play Latest at launch: wins over the episode the page reopens, and the page shows it playing')
check(re.search(r'native-launch resumed=true', log) and playing('cold-resume', False), 'Resume at launch: the last episode, from the app')
ra = get('resume-after-end'); e, a = ra.get('ended', {}), ra.get('after', {})
check(e.get('page', {}).get('id') == newest and e.get('page', {}).get('done') and e.get('native', {}).get('paused')
      and ra.get('latest') == newest and a.get('page', {}).get('id') == older and a.get('page', {}).get('paused') is False
      and a.get('nativeKey') == older and a.get('native', {}).get('paused') is False,
      'Resume after the episode ended with the page frozen (snapshot still naming it): the next one, not the same over again')
u = get('cold-unknown'); up = u.get('page', {})
check(re.search(r'native-launch started unknown', log) and up.get('id') == 'st-gone' and up.get('title') == 'Episode with no article'
      and up.get('paused') is False and u.get('nativeKey') == 'st-gone' and u.get('native', {}).get('paused') is False,
      'an episode the page has no article for: shown from the episode data, playing')
# the Listening widget's shows (after two hours without playback)
shows = snap.get('shows', [])
check(len(shows) == 1 and shows[0].get('title') == 'Self-test podcast' and shows[0].get('kind') == 'podcast' and shows[0].get('unread', 0) >= 1
      and shows[0].get('art', '').endswith('/art.png') and shows[0].get('priority') is False,
      "the page's snapshot names the podcast as a show: kind, unread, artwork")
check(snap.get('listeningGrid') is True, 'Listening entry with nothing ever played: the shows')
check(ps.get('entryGrid') is False and 0 <= ps.get('updatedAgo', -1) < 30 and len(ps.get('timeline', [])) == 2
      and 7100 < ps['timeline'][1].get('in', 0) <= 7200 and ps['timeline'][1].get('grid') is True,
      'just paused: the episode now, and an entry turning to the shows two hours after the pause')
lf = get('link-feed')
check(lf.get('ok') and lf.get('view') == 'feed' and lf.get('viewId') == shows[0].get('id') if shows else False,
      'feedme://feed/<id> through iOS opens that feed')
sh = get('shows'); b, a = sh.get('before2h', {}), sh.get('after2h', {})
check(b.get('grid') is False and b.get('episode') == 'st-ep' and b.get('entries') == 2 and abs(b.get('switchIn', 0) - 3600) < 2
      and b.get('switchGrid') is True and b.get('switchEpisode') == 'st-ep', 'paused 1 h ago: the episode, and the shows at the 2 h mark')
check(a.get('grid') is True and a.get('episode') == 'st-ep' and a.get('isLatest') is False and len(a.get('tiles', [])) == 8 and a.get('art') == 7,
      'paused 3 h ago: the shows, the paused episode in the reserved tile')
check(sh.get('playing', {}).get('grid') is False and sh.get('playing', {}).get('entries') == 1, 'playing: the episode, no switch entry')
check(sh.get('stalePlaying', {}).get('grid') is True and sh.get('stalePlaying', {}).get('playing') is False, '"playing" left 3 h ago by a stopped player: the shows')
check(sh.get('never', {}).get('grid') is True and sh.get('never', {}).get('episode') == 'st-new' and sh.get('never', {}).get('isLatest') is True
      and sh.get('never', {}).get('episodeArt') is True, "nothing ever played: the shows, the newest episode (its show's artwork) in the reserved tile")
check(sh.get('finished', {}).get('grid') is True and sh.get('finished', {}).get('episode') == 'st-new', 'finished episode: the newest one in the reserved tile')
check(sh.get('noShows', {}).get('grid') is False and sh.get('noShows', {}).get('episode') == 'st-ep', 'no shows: the episode, as before')
check(sh.get('noStamp', {}).get('grid') is True, 'a player stored without a time (older version): counts as long ago')
check(sh.get('oldPage') == {'decoded': True, 'shows': 0, 'unread': 4} and sh.get('oldPlayer') == {'decoded': True, 'updated': False},
      'snapshots stored by the older version still decode')
check(sh.get('lenient') == {'decoded': True, 'unread': 0, 'headlines': ['h1', 'h2'], 'latest': 'a', 'latestV': 1, 'next': True, 'shows': 1,
                            'folders': ['A', 'B'], 'feedUrls': 0, 'writtenV': 1, 'h1Date': 1700000000},
      'App Group data decodes leniently (defaults, bad values left out) and is written with its version (v)')
check(sh.get('reload') == {'showsOnlyUnread': False, 'showsOnlyListening': True, 'headlineUnread': True, 'headlineListening': False, 'stampOnly': True},
      'reloads only the widget whose data changed; a new play time alone reloads nothing')
check(sh.get('art') == {'w': 180, 'h': 180}, 'show artwork kept as a 180 px square')
check(sh.get('link') == 'feedme://feed/a%2Fb%20c', 'FeedMeLink.feed percent-encodes the id')
check(sh.get('liveUpdated') is True, 'AudioEngine stamps when it last played')
check(len(re.findall(r'native-widget \S+ drawn', log)) == 20, 'widgets drawn')
# hardening (#43)
h = get('hardening')
check(h.get('fetchBig') == 'Response too large' and h.get('fetchBigStream') == 'Response too large',
      'fetch over 15 MB refused, with and without a Content-Length')
check(h.get('pictureBig') == 'Picture too large' and h.get('pictureBigStream') == 'Picture too large'
      and h.get('iconBig') == 'Icon too large' and h.get('showArtBig') == 'refused', 'pictures, icons and show art over their limits refused')
check(h.get('fetchSmallStream') is True and h.get('pictureSmall') == 'ok', 'answers under the limits still read in full')
check(0 < h.get('tall', {}).get('h', 0) <= 4000 and h.get('artwork') == {'w': 600, 'h': 400},
      'a very tall picture kept at most 4000 px long; Now Playing artwork at 600 px')
check(h.get('oldFormat') == 12.5, 'saved places in the older format still read')
check(h.get('trim') == {'count': 40, 'newest': True, 'dropped': False, 'lastKept': True, 'oldFormat': False}, 'saved places: the oldest go first')
check(29 <= h.get('switchSaved', -1) <= 32, 'switching episodes saves the place left')
check(h.get('bridge') == ['ok'] * 7, 'NaN, inf and huge numbers through the bridge: answered, no crash')
print('native checks: ' + ('all passed' if not bad else 'FAILED: ' + '; '.join(bad)))
sys.exit(1 if bad else 0)
PY
