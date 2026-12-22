#!/bin/bash
# Simulator check of the share extension's preview (Share/FeedDiscovery.swift, #50): compiles it with the shared
# download and address code (Shared/) into a small command-line program for the simulator and runs it there, against
# local pages: a feed, a page that names its feeds in a <head> past which it runs to 2 MB (cut at the 1.5 MB limit,
# not refused, as YouTube's pages were), a page that names none (its own title and picture; the link itself is
# handed over), and a page that isn't there. No internet needed; no app install.
# Usage: ios/scripts/sharetest-sim.sh ["iPhone 16 Pro Max"]   (WORK, MEDIA_PORT as for selftest-sim.sh)
set -euo pipefail
cd "$(dirname "$0")/../.."
SIM=${1:-iPhone 16 Pro Max}
WORK=${WORK:-${TMPDIR:-/tmp}/feedme-sharetest}; SITE="$WORK/share-site"; mkdir -p "$SITE" "$WORK/sharetest"
MEDIA_PORT=${MEDIA_PORT:-8094}
B="http://127.0.0.1:$MEDIA_PORT"

printf '<?xml version="1.0"?><rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd"><channel><title>Share test podcast</title><description>A feed</description><itunes:image href="%s/art.png"/><item><title>One</title><enclosure url="%s/e.m4a" type="audio/mp4" length="1"/></item><item><title>Two</title></item></channel></rss>\n' "$B" "$B" > "$SITE/feed.xml"
python3 - "$SITE/big.html" "$B" <<'PY'
import sys
head = ('<!doctype html><html><head><title>Ignored &amp; title</title>'
        '<meta property="og:title" content="Big &amp; Busy Page"><meta property="og:site_name" content="Share Test Site">'
        '<meta property="og:image" content="/art.png">'
        '<link rel="alternate" type="application/rss+xml" title="Main feed" href="/feed.xml">'
        '<link rel="alternate" type="application/atom+xml" title="Comments feed" href="/comments/feed">'
        '<link rel="alternate" type="application/rss+xml" title="Podcast" href="%s/podcast.xml">' % sys.argv[2])
filler = '<script>' + 'x' * (2 << 20) + '</script>'  # a page past the 1.5 MB limit, like a YouTube channel's
open(sys.argv[1], 'w').write(head + filler + '</head><body>é</body></html>')
PY
printf '<!doctype html><html><head><title>Just a page</title><meta name="twitter:image" content="%s/pic.png"></head><body>Hi</body></html>\n' "$B" > "$SITE/plain.html"

cat > "$WORK/sharetest/main.swift" <<'EOF'
import Foundation
let base = CommandLine.arguments[1]
Task {
    for p in ["feed.xml", "big.html", "plain.html", "missing.html"] {
        let c = await FeedDiscovery.discover(URL(string: base + p)!)
        let j = c.map { ["title": $0.title, "subtitle": $0.subtitle, "kind": $0.kind.rawValue, "feed": $0.feedURL.absoluteString,
                         "resolved": $0.resolved, "art": $0.artworkURL?.absoluteString ?? "", "items": $0.itemCount] as [String: Any] }
        print("SHARETEST " + p + " " + String(data: try! JSONSerialization.data(withJSONObject: j), encoding: .utf8)!)
    }
    exit(0)
}
RunLoop.main.run()
EOF
SDK=$(xcrun --sdk iphonesimulator --show-sdk-path)
xcrun --sdk iphonesimulator swiftc -target "$(uname -m)-apple-ios17.0-simulator" -sdk "$SDK" -O -o "$WORK/sharetest/run" \
  "$WORK/sharetest/main.swift" ios/Share/FeedDiscovery.swift ios/Shared/LimitedDownload.swift ios/Shared/WebAddress.swift

python3 ios/scripts/range_serve.py "$SITE" "$MEDIA_PORT" >/dev/null 2>&1 & P=$!
trap 'kill $P 2>/dev/null || true' EXIT
sleep 1
UDID=$(xcrun simctl list devices available -j | python3 -c 'import json, sys; print(next(d["udid"] for r in json.load(sys.stdin)["devices"].values() for d in r if d["name"] == sys.argv[1]))' "$SIM")
xcrun simctl boot "$UDID" 2>/dev/null || true
xcrun simctl bootstatus "$UDID" -b >/dev/null
xcrun simctl spawn "$UDID" "$WORK/sharetest/run" "$B/" | tee "$WORK/sharetest.log"

python3 - "$WORK/sharetest.log" "$B" <<'PY'
import json, re, sys
r = {m.group(1): json.loads(m.group(2)) for m in re.finditer(r'SHARETEST (\S+) (\[.*\])', open(sys.argv[1]).read())}
b = sys.argv[2]; bad = []
def check(ok, what):
    if not ok: bad.append(what)
f, big, plain = r.get('feed.xml', []), r.get('big.html', []), r.get('plain.html', [])
check(len(f) == 1 and f[0]['title'] == 'Share test podcast' and f[0]['kind'] == 'podcast' and f[0]['items'] == 2 and f[0]['resolved']
      and f[0]['art'] == b + '/art.png', 'a feed: its own title, kind, items and picture')
check(len(big) == 2 and big[0]['feed'] == b + '/feed.xml' and big[0]['title'] == 'Big & Busy Page' and big[0]['subtitle'] == 'Share Test Site'
      and big[0]['art'] == b + '/art.png' and big[1]['title'] == 'Podcast' and big[1]['kind'] == 'podcast',
      'a 2 MB page: cut at the limit, not refused; its feeds (not the comments feed), title and picture')
check(len(plain) == 1 and plain[0]['feed'] == b + '/plain.html' and not plain[0]['resolved'] and plain[0]['title'] == 'Just a page'
      and plain[0]['art'] == b + '/pic.png', 'a page with no feeds: a preview of it, the link handed over as it is')
check(r.get('missing.html') == [], 'a page that is not there: no preview')
print('share preview checks: ' + ('all passed' if not bad else 'FAILED: ' + '; '.join(bad)))
sys.exit(1 if bad else 0)
PY
