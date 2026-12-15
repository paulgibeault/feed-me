#!/bin/bash
# Deploy Feed Me into Home Assistant (/config/www/feed-me → https://homeassistant.local/local/feed-me/).
# Follows the home-view ha-deploy recipe and reuses its icon inliner, live check and CA cert.
# Usage: ./deploy-ha.sh [user@host]   (or set HA_HOST; default root@homeassistant.local)
set -euo pipefail
cd "$(dirname "$0")"

HV=${HOME_VIEW:-$HOME/work/home-view}
HOST=${1:-${HA_HOST:-root@homeassistant.local}}
VERSION=$(date +%Y.%m.%d-%H%M%S)
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT

# Refuse to ship a script that doesn't parse: the page would show only its static header (2026-11-09).
python3 -c 's=open("index.html").read(); open("'"$STAGE"'/app.js","w").write(s[s.rindex("<script>")+8:s.rindex("</script>")])'
node --check "$STAGE/app.js" || { echo "index.html: the app script has a syntax error; not deploying" >&2; exit 1; }
node --check sw.js
rm "$STAGE/app.js"

mkdir -p "$STAGE/feed-me"
cp index.html sw.js manifest.webmanifest icon.svg icon-180.png icon-192.png icon-512.png icon-maskable-512.png "$STAGE/feed-me/"
sed -i '' "s/const VERSION = 'dev'/const VERSION = '$VERSION'/" "$STAGE/feed-me/sw.js"
grep -q "const VERSION = '$VERSION'" "$STAGE/feed-me/sw.js"
sed -i '' "s/<meta name=\"feedme-version\" content=\"dev\">/<meta name=\"feedme-version\" content=\"$VERSION\">/" "$STAGE/feed-me/index.html"
grep -q "content=\"$VERSION\"" "$STAGE/feed-me/index.html"

# iOS can't load Home Screen icons from this private-CA host; inline them in the staged copy.
node "$HV/scripts/inline-icons.mjs" . "$STAGE/feed-me" index.html

ssh -o HostKeyAlias=homeassistant.local "$HOST" 'mkdir -p /config/www/feed-me'
rsync -a --delete -e "ssh -o HostKeyAlias=homeassistant.local" "$STAGE/feed-me/" "$HOST:/config/www/feed-me/"
(cd "$HV" && scripts/verify-live.sh "$STAGE/feed-me" https://homeassistant.local/local/feed-me)
echo "Deployed Feed Me $VERSION to $HOST:/config/www/feed-me"
