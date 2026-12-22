#!/bin/bash
# Build the app for the simulator, serve this checkout's index.html with range_serve.py, and run the native-audio
# self-test (FeedMe/SelfTest.swift) on it; then check the bundled page: storage across relaunches and the one-time
# move of data from the HA origin; then the native features (scripts/nativetest-sim.sh). Prints the SELFTEST lines and
# asserts them (the audio steps with scripts/check-selftest.py); exits non-zero if a run doesn't finish or a check fails.
# Usage: ios/scripts/selftest-sim.sh ["iPhone 16 Pro"]   (EXTENSIONS=NO: build as the free team does, no widgets)
#
# No internet needed (#46): the app runs in its no-internet mode (FeedMe/OfflineGuard.swift: only loopback addresses
# are reachable, everything else fails as if offline and is logged as `SELFTEST offline-blocked <host>`). The
# http-to-https upgrade, redirects and saved pictures are checked against the media server, which also answers https
# as feedme.localhost, with a self-signed certificate made here ($WORK/tls) and added to the simulator's trusted roots.
# NETWORK=1 is the separate internet smoke test: no-internet mode off, and the steps on real sites run too (NPR, the
# starter feeds, the old built-in http feeds, httpbin, httpforever, acast; then the YouTube player through yt.html).
set -euo pipefail
cd "$(dirname "$0")/../.."
SIM=${1:-iPhone 16 Pro}
# WORK, APP_PORT and MEDIA_PORT can be set so several checkouts can run self-tests at once (on different simulators).
WORK=${WORK:-${TMPDIR:-/tmp}/feedme-selftest}; mkdir -p "$WORK/media"
APP_PORT=${APP_PORT:-8093}; MEDIA_PORT=${MEDIA_PORT:-8094}
NETWORK=${NETWORK:-0}
# every launch below (and nativetest-sim.sh's) inherits this: only loopback addresses, unless NETWORK=1
if [ "$NETWORK" = 1 ]; then export SIMCTL_CHILD_FEEDME_OFFLINE=0; else export SIMCTL_CHILD_FEEDME_OFFLINE=1; fi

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
# two feeds for the fetch step: one on 127.0.0.1 (plain http), one on feedme.localhost (asked for over https)
news() { # news <base> <guid prefix>
  local now; now=$(LC_ALL=C date -u "+%a, %d %b %Y %H:%M:%S GMT")
  echo "<?xml version=\"1.0\"?><rss version=\"2.0\"><channel><title>Self-test news</title><link>$1</link><description>Self-test</description>"
  for i in 1 2 3; do echo "<item><title>Self-test story $i</title><link>${1}article.html?$2$i</link><guid>$2$i</guid><pubDate>$now</pubDate><description><![CDATA[<p>Story $i of the self-test feed, <img src=\"${1}pic.png\" alt=\"\"> with a picture.</p>]]></description></item>"; done
  echo "</channel></rss>"; }
news "http://127.0.0.1:$MEDIA_PORT/" st-news- > "$WORK/media/news.xml"
news "http://feedme.localhost:$MEDIA_PORT/" st-news2- > "$WORK/media/news2.xml"

# https for feedme.localhost on the media server: a self-signed certificate for that name only (made once, a year)
TLS="$WORK/tls"; mkdir -p "$TLS"
if ! openssl x509 -checkend 864000 -noout -in "$TLS/cert.pem" >/dev/null 2>&1 || [ ! -f "$TLS/server.pem" ]; then
  openssl req -x509 -newkey rsa:2048 -nodes -days 365 -subj "/CN=Feed Me self-test (feedme.localhost)" \
    -addext "subjectAltName=DNS:feedme.localhost" -addext "basicConstraints=critical,CA:true" \
    -addext "keyUsage=critical,digitalSignature,keyEncipherment,keyCertSign" -addext "extendedKeyUsage=serverAuth" \
    -keyout "$TLS/key.pem" -out "$TLS/cert.pem" >/dev/null 2>&1
  cat "$TLS/cert.pem" "$TLS/key.pem" > "$TLS/server.pem"
fi

python3 ios/scripts/range_serve.py . $APP_PORT & P1=$!
python3 ios/scripts/range_serve.py "$WORK/media" $MEDIA_PORT --tls="$TLS/server.pem" & P2=$!
trap 'kill $P1 $P2 2>/dev/null || true' EXIT

# with the widgets and share extension (the simulator needs no provisioning for their App Group); EXTENSIONS=NO
# builds as the free team does
EXTENSIONS=${EXTENSIONS:-YES}
# by its id: a name alone means the newest iOS, and some simulators (iPhone 15 Pro here) only have an older one
UDID=$(xcrun simctl list devices available -j | python3 -c 'import json, sys; print(next(d["udid"] for r in json.load(sys.stdin)["devices"].values() for d in r if d["name"] == sys.argv[1]))' "$SIM")
# the app's bundle ID, from the project (not hard-coded); passed on to nativetest-sim.sh
BUNDLE_ID=${BUNDLE_ID:-$(xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -showBuildSettings -json 2>/dev/null \
  | python3 -c 'import json, sys; print(next(t["buildSettings"]["PRODUCT_BUNDLE_IDENTIFIER"] for t in json.load(sys.stdin) if t["target"] == "FeedMe"))')}
xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -destination "id=$UDID" \
  -derivedDataPath "$WORK/dd" FEEDME_EXTENSIONS="$EXTENSIONS" build -quiet
xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" -b >/dev/null
xcrun simctl keychain "$UDID" add-root-cert "$TLS/cert.pem" # trusted on this simulator only (the self-test's https)
xcrun simctl install "$SIM" "$WORK/dd/Build/Products/Debug-iphonesimulator/FeedMe.app"
xcrun simctl terminate "$SIM" "$BUNDLE_ID" 2>/dev/null || true

xcrun simctl launch --console-pty --terminate-running-process "$SIM" "$BUNDLE_ID" \
  -FeedMeURL "http://localhost:$APP_PORT/index.html" -FeedMeSelfTest "http://127.0.0.1:$MEDIA_PORT/episode.m4a" \
  -FeedMeNetwork "$([ "$NETWORK" = 1 ] && echo YES || echo NO)" > "$WORK/console.log" 2>&1 &
L=$!
for _ in $(seq 1 $([ "$NETWORK" = 1 ] && echo 240 || echo 150)); do grep -q "SELFTEST done" "$WORK/console.log" && break; sleep 1; done
xcrun simctl io "$SIM" screenshot "$WORK/screen.png" >/dev/null 2>&1 || true
kill $L 2>/dev/null || true
grep -o "SELFTEST.*" "$WORK/console.log" || { echo "no SELFTEST output; see $WORK/console.log"; exit 1; }
grep -q "SELFTEST done" "$WORK/console.log" || { echo "self-test did not finish"; exit 1; }
echo "screenshot: $WORK/screen.png"
# assert the audio steps (not just that they finished); the bundle and native checks still run, the exit code says
AUDIO=0; python3 ios/scripts/check-selftest.py "$WORK/console.log" $([ "$NETWORK" = 1 ] && echo --network) || AUDIO=1

# NETWORK=1: YouTube's player on the bundled page, in the reader through yt.html on GitHub Pages and in an article's
# own iframe (SelfTest.ytCheck)
if [ "$NETWORK" = 1 ]; then
  xcrun simctl launch --console-pty --terminate-running-process "$SIM" "$BUNDLE_ID" -FeedMeYTTest M7lc1UVf-VE > "$WORK/yt.log" 2>&1 &
  L=$!
  for _ in $(seq 1 90); do grep -q "SELFTEST yt-done" "$WORK/yt.log" && break; sleep 1; done
  kill $L 2>/dev/null || true; xcrun simctl terminate "$SIM" "$BUNDLE_ID" 2>/dev/null || true
  python3 - "$WORK/yt.log" <<'PY' || AUDIO=1
import json, re, sys
m = re.search(r'SELFTEST yt (\{.*\})', open(sys.argv[1], errors='replace').read())
y = json.loads(m.group(1)) if m else {}
print('SELFTEST yt ' + (m.group(1)[:600] if m else 'missing'))
bad = [w for ok, w in [
    (bool(y), 'the yt step ran'),
    (str(y.get('wrapper', '')).startswith('https://'), 'the bundled page uses the yt.html player page'),
    ((y.get('loaded') or {}).get('ready'), 'the reader loaded the player page'),
    ((y.get('playing') or {}).get('state') == 1 and (y.get('playing') or {}).get('podcastPaused', 0) >= 1, 'the video played (pausing the podcast)'),
    ((y.get('paused') or {}).get('state') == 2, 'the video paused'),
    ((y.get('resumed') or {}).get('state') == 1, 'the video resumed after a seek'),
    ((y.get('podcastStarted') or {}).get('state') == 2, 'a podcast starting paused the video'),
    ((y.get('embed') or {}).get('ready'), "an article's own YouTube iframe loaded"),
] if not ok]
print('YouTube checks (network): ' + ('all passed' if not bad else 'FAILED: ' + '; '.join(bad)))
sys.exit(1 if bad else 0)
PY
fi

# The bundled page (feedme-app://app/, no -FeedMeURL): a new install, then one moving data over from the HA origin.
# Each phase is a separate launch, so localStorage and IndexedDB must survive the app quitting.
phase() { # phase <name> [launch args…]
  local p=$1; shift
  xcrun simctl launch --console-pty --terminate-running-process "$SIM" "$BUNDLE_ID" -FeedMeBundleTest "$p" -FeedMeSelfTestImage "http://127.0.0.1:$MEDIA_PORT/pic.png" "$@" > "$WORK/bundle-$p.log" 2>&1 &
  local l=$!
  for _ in $(seq 1 60); do grep -q "SELFTEST bundle-done" "$WORK/bundle-$p.log" && break; sleep 1; done
  kill $l 2>/dev/null || true; xcrun simctl terminate "$SIM" "$BUNDLE_ID" 2>/dev/null || true
  grep -o "SELFTEST bundle.*\|FeedMe migration.*\|FeedMe: dropping.*" "$WORK/bundle-$p.log" | tee -a "$WORK/bundle.log" || true
}
fresh_install() { xcrun simctl uninstall "$SIM" "$BUNDLE_ID"; xcrun simctl install "$SIM" "$WORK/dd/Build/Products/Debug-iphonesimulator/FeedMe.app"; }
: > "$WORK/bundle.log"
fresh_install; phase fresh; phase relaunch
# small odd-sized export chunks (64 KB + 1): some boundaries fall inside an emoji and must move off it
fresh_install; phase migrated -FeedMeSeedHA YES -FeedMeMigrationChunk 65537; phase migrated2
# a move slower than its timeout: the person continues without it, the late run must change nothing, and the next
# launch moves the data in (the old data winning over the starter feeds the skipped launch wrote, and over the fresh
# copies of two old articles it wrote)
fresh_install; phase slow -FeedMeSeedHA YES -FeedMeMigrationDelay 25 -FeedMeMigrationTimeout 15 -FeedMeMigrationContinue YES; phase retried
BUNDLE=0; python3 - "$WORK/bundle.log" <<'PY' || BUNDLE=1
import json, re, sys
log = open(sys.argv[1]).read(); r = {}; bad = []
for m in re.finditer(r'SELFTEST bundle (\{.*\}) migration=(.*)', log):
    j = json.loads(m.group(1)); j['migration'] = m.group(2); r[j['phase']] = j
old = [json.loads(x) for x in re.findall(r'SELFTEST bundle-old-origin (\{.*\})', log)]
late = [json.loads(x) for x in re.findall(r'SELFTEST bundle-late (\{.*\})', log)]
def check(ok, what):
    if not ok: bad.append(what)
for p in ('fresh', 'relaunch', 'migrated', 'migrated2', 'slow', 'retried'):
    j = r.get(p); check(j, p + ' ran')
    if j: check(j['href'] == 'feedme-app://app/index.html' and j['ready'] and not j['sw'], p + ': bundled page booted')
f, rl, m, m2, sl, rt = (r.get(p, {}) for p in ('fresh', 'relaunch', 'migrated', 'migrated2', 'slow', 'retried'))
check(f.get('migration') == 'nothing' and f.get('offerOld') == '1' and f.get('feeds', 0) > 1, 'fresh: starter feeds, offer pending')
check(f.get('cspBlocksInline') is True, 'fresh: nonce CSP blocks un-nonced inline script')
check(rl.get('lsMarker') == f.get('wrote') and rl.get('idbMarker') == f.get('wrote'), 'relaunch: localStorage and IndexedDB kept')
check(m.get('firstFeed') == 'Migrated feed' and m.get('fontSize') == 23 and m.get('migArticles') == 301 and m.get('migRead') == 150
      and m.get('bigKB', 0) > 4000 and m.get('bigStarred') and m.get('offerOld') is None
      # the web app's sign-in (feedme.ha) is handed to the app's Keychain and removed from page storage
      and m.get('ha') is None and m.get('nativeHA') == 'https://ha.invalid' and m.get('signedIn')
      and str(m.get('migration', '')).startswith('copied'), 'migrated: feeds, settings, read state, cache, HA tokens moved')
check(m.get('emoji') is True and re.search(r'FeedMe migration: \d+ chunks ended one short', log),
      'migrated: emoji across chunk boundaries arrived intact')
check(m2.get('lsMarker') == m.get('wrote') and m2.get('idbMarker') == m.get('wrote') and m2.get('migArticles') == 301, 'migrated2: kept, not copied again')
check(sl.get('migration') == 'nil' and sl.get('firstFeed') != 'Migrated feed' and sl.get('feeds', 0) > 1 and sl.get('migArticles') == 0
      and sl.get('wroteOverlap'),
      'slow: timed out, continued on the starter feeds')
# a reinstall: the Keychain still has the sign-in adopted in 'migrated', UserDefaults (haURL) doesn't: it is dropped
check(sl.get('signedIn') is False and sl.get('nativeHA') is None and 'dropping a Home Assistant sign-in left from an earlier install' in log,
      'slow: sign-in left in the Keychain from before the reinstall dropped')
lt = late[0] if late else {}
check(lt.get('discarded') == 1 and lt.get('migration') == 'nil' and lt.get('skipped') is True
      and lt.get('page', {}).get('firstFeed') == sl.get('firstFeed') and lt.get('page', {}).get('fontSize') != 23,
      'slow: the late run was discarded (wrote nothing, not marked done)')
check(rt.get('firstFeed') == 'Migrated feed' and rt.get('fontSize') == 23 and rt.get('migArticles') == 301 and rt.get('migRead') == 150
      and rt.get('beforeMoveFeeds') and str(rt.get('migration', '')).startswith('copied'), 'retried: moved on the next launch, old data won')
check(rt.get('mig0') == {'read': True, 'title': 'Migrated 0', 'fetchedAgain': True} and rt.get('bigStarred') and rt.get('bigKB', 0) > 4000
      and rt.get('emoji') is True and '2 merged after a skip' in str(rt.get('migration')),
      'retried: articles the skipped launch fetched again keep the old read state, star and saved text')
check(len(old) >= 3 and all(o.get('articles') == 302 and o.get('feeds') == 1 for o in old), 'old origin untouched')
print('bundle checks: ' + ('all passed' if not bad else 'FAILED: ' + '; '.join(bad)))
sys.exit(1 if bad else 0)
PY

# Siri and Shortcuts, feedme:// links, "Add to Feed Me" and the widgets: their own script, on this simulator and build
kill $P1 $P2 2>/dev/null || true; sleep 1
WORK="$WORK" MEDIA_PORT="$MEDIA_PORT" EXTENSIONS="$EXTENSIONS" BUNDLE_ID="$BUNDLE_ID" ios/scripts/nativetest-sim.sh "$SIM"
[ "$AUDIO$BUNDLE" = 00 ] || { echo "self-test FAILED: $([ $AUDIO = 1 ] && echo 'audio checks ')$([ $BUNDLE = 1 ] && echo 'bundle checks')"; exit 1; }
echo "self-test: all checks passed"
