#!/bin/bash
# Verify Feed Me's NGINX customization is live on HA (read-only).
# Usage: nginx/check.sh [base URL]   (default https://homeassistant.local)
set -uo pipefail
B=${1:-https://homeassistant.local}
CA=${HOME_VIEW:-$HOME/work/home-view}/app/ca.crt
C=(curl -s --cacert "$CA" -o /dev/null -m 30)
ok=1; t() { local want=$1 label=$2; shift 2; local got; got=$("${C[@]}" -w '%{http_code}' "$@"); printf '%-46s %s\n' "$label" "$got"; [ "$got" = "$want" ] || { echo "  expected $want" >&2; ok=0; }; }
t 200 "Home dashboard"              "$B/local/hub/index.html"
t 200 "HA frontend"                 "$B/"
t 302 "Feed Me folder → index.html" "$B/local/feed-me/"
t 200 "Feed Me app"                 "$B/local/feed-me/index.html"
t 200 "Proxy: Hackaday (http→https redirect)" "$B/local/feed-me/proxy/http/www.hackaday.com/rss.xml"
t 200 "Proxy: Wired"                "$B/local/feed-me/proxy/http/feeds.wired.com/wired/index"
t 200 "Proxy: Idaho Press"          "$B/local/feed-me/proxy/http/www.idahopress.com/search/?f=rss&t=article&c=eyeonboise&l=50&s=start_time&sd=desc"
t 400 "Proxy refuses LAN IP"        "$B/local/feed-me/proxy/http/10.0.0.59/"
t 400 "Proxy refuses HA internal"   "$B/local/feed-me/proxy/http/homeassistant.local.hass.io/"
h=$(curl -s --cacert "$CA" -D - -o /dev/null "$B/local/feed-me/proxy/https/hackaday.com/rss.xml")
for hdr in "content-type: text/plain" "x-content-type-options: nosniff" "content-security-policy: sandbox" "x-feedme-proxy: 1"; do
  grep -qi "^$hdr" <<<"$h" && echo "header ok: $hdr" || { echo "header MISSING: $hdr" >&2; ok=0; }
done
[ $ok = 1 ] && echo "All good." || { echo "CHECK FAILED" >&2; exit 1; }
