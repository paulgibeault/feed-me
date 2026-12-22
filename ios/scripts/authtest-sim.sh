#!/bin/bash
# Home Assistant in the app, against a mock HA (scripts/mock_ha.py): no HA, adopting the web app's sign-in, sync and
# the Home feed only (the app makes its to-do list through ha.createHomeFeed; no Play on TV, no other REST or service
# calls), sign-out (revoke), sign-in through the sign-in sheet (PKCE,
# client_id page checked like HA does), "Don't sync on this phone", disconnect. Then the choice of client_id for an HA
# that can't reach the public page: the sheet is cancelled, "Try the other sign-in method" signs in with
# <ha>/local/feed-me/, which is then tried first. Prints the SELFTEST-AUTH lines (FeedMe/AuthSelfTest.swift); exits
# non-zero if a check fails.
# Usage: ios/scripts/authtest-sim.sh ["iPhone 16 Pro"]   (AUTH_BYPASS=1 skips the system sheet)
set -euo pipefail
cd "$(dirname "$0")/../.."
SIM=${1:-iPhone 16 Pro}
WORK=${WORK:-${TMPDIR:-/tmp}/feedme-authtest}; mkdir -p "$WORK"
APP_PORT=${APP_PORT:-8095}; HA_PORT=${HA_PORT:-8096}
# no internet: the app reaches only loopback addresses (FeedMe/OfflineGuard.swift); FEEDME_OFFLINE=0 turns that off
export SIMCTL_CHILD_FEEDME_OFFLINE=${FEEDME_OFFLINE:-1}

python3 ios/scripts/range_serve.py . $APP_PORT & P1=$!
python3 ios/scripts/mock_ha.py $HA_PORT --expires-in ${EXPIRES_IN:-1800} & P2=$!
trap 'kill $P1 $P2 2>/dev/null || true' EXIT

# by its id: a name alone means the newest iOS, and some simulators (iPhone 15 Pro here) only have an older one
UDID=$(xcrun simctl list devices available -j | python3 -c 'import json, sys; print(next(d["udid"] for r in json.load(sys.stdin)["devices"].values() for d in r if d["name"] == sys.argv[1]))' "$SIM")
# the app's bundle ID, from the project (not hard-coded), as in selftest-sim.sh; BUNDLE_ID overrides it
BUNDLE_ID=${BUNDLE_ID:-$(xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -showBuildSettings -json 2>/dev/null \
  | python3 -c 'import json, sys; print(next(t["buildSettings"]["PRODUCT_BUNDLE_IDENTIFIER"] for t in json.load(sys.stdin) if t["target"] == "FeedMe"))')} ||
  { echo "couldn't read PRODUCT_BUNDLE_IDENTIFIER (xcodebuild -showBuildSettings failed); set BUNDLE_ID" >&2; exit 1; }
xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -destination "id=$UDID" \
  -derivedDataPath "$WORK/dd" build -quiet
xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" -b >/dev/null
xcrun simctl uninstall "$SIM" "$BUNDLE_ID" 2>/dev/null || true # fresh page storage (the app resets its Keychain item)
xcrun simctl install "$SIM" "$WORK/dd/Build/Products/Debug-iphonesimulator/FeedMe.app"

# the mock HA's sign-in page: Feed Me's own index.html, which must declare the feedme:// redirect in its first 10 kB
xcrun simctl launch --console-pty --terminate-running-process "$SIM" "$BUNDLE_ID" \
  -FeedMeURL "http://localhost:$APP_PORT/index.html" -FeedMeAuthTest "http://127.0.0.1:$HA_PORT" \
  -haClientID "http://localhost:$APP_PORT/index.html" -FeedMeAuthBypass "$([ "${AUTH_BYPASS:-0}" = 1 ] && echo YES || echo NO)" \
  > "$WORK/console.log" 2>&1 &
L=$!
for _ in $(seq 1 150); do grep -q "SELFTEST-AUTH done" "$WORK/console.log" && break; sleep 1; done
xcrun simctl io "$SIM" screenshot "$WORK/screen.png" >/dev/null 2>&1 || true
kill $L 2>/dev/null || true
grep -o "SELFTEST-AUTH.*" "$WORK/console.log" || { echo "no SELFTEST-AUTH output; see $WORK/console.log"; exit 1; }
grep -q "SELFTEST-AUTH done" "$WORK/console.log" || { echo "auth self-test did not finish"; exit 1; }
python3 - "$WORK/console.log" <<'PY'
import json, re, sys
log = open(sys.argv[1]).read()
def grab(tag):
    m = re.search(rf'SELFTEST-AUTH {tag} (\{{.*\}})', log)
    return json.loads(m.group(1)) if m else {}
adopted = grab('adopted')
final = grab('mock-final')
ml = final.get('log', [])
bad = []
def check(ok, what):
    if not ok: bad.append(what)
noha, disc = grab('no-ha'), grab('disconnected')
check(noha.get('homeOn') is False and disc.get('homeOn') is False, 'Home must be off without Home Assistant')
check(noha.get('signInNoHA') == 'Connect Home Assistant first' and noha.get('signInNoHAState') is False,
      f"signing in with no Home Assistant must say Connect Home Assistant first: {noha.get('signInNoHA')}")
check(adopted.get('homeOn') is True, 'Home must be on once signed in')
home = adopted.get('home') or {}
check(home.get('fetched') is True and home.get('row') is True, f'Home must load for an admin, making its list: {home}')
check(final.get('todo') == [], f"the app must have made the Home Feed list (todo.home_feed): {final.get('todo')}")
check(any('config_entries/flow/f1' in l and '"todo_list_name": "Home Feed"' in l for l in ml), 'the list is made with the Local To-do flow, named Home Feed')
check(adopted.get('tvShown') is False, 'Play on TV must be hidden in the app')
check('Unknown method ha.api' in str(adopted.get('haApi', '')), 'ha.api must not exist in the app')
check(bool(ml), 'mock HA log must be non-empty')
g = grab('g9-g12')
check(g.get('refusedAuth') is False and g.get('signedInAfter403') is True and g.get('after') == 'ok', f'G9: a 403 on refresh (no invalid_grant) must not end the session: {g}')
check(str(g.get('lan', '')).startswith('refused: ') and 'https://' in str(g.get('lan')), f'G12: normalize must refuse http to the LAN: {g.get("lan")}')
check(g.get('loopback') == 'http://127.0.0.1:8123', f'G12: a Debug build takes loopback http (the mocks): {g.get("loopback")}')
check(g.get('bare') == 'https://homeassistant.local:8123' and g.get('https') == 'https://ha.example', f'G12: https added or kept: {g}')
api = [l for l in ml if l.startswith('api ') and not l.startswith('api /api/config/config_entries/flow')]
check(not api, f'unexpected REST calls: {api}')
other = [c for c in final.get('calls', []) if c.get('domain') != 'todo']
check(not other, f'unexpected service calls: {other}')
print('sync and Home checks: ' + ('all passed' if not bad else 'FAILED: ' + '; '.join(bad)))
sys.exit(1 if bad else 0)
PY
echo "screenshot: $WORK/screen.png"

# An HA without internet (the mock refuses every client_id page but its own), the public page stood in for by the
# served index.html, so the phone sees it declare the redirect but HA can't fetch it.
PUBLIC="http://localhost:$APP_PORT/index.html"; LOCAL="http://127.0.0.1:$HA_PORT/local/feed-me/"
curl -fsS "http://127.0.0.1:$HA_PORT/mock/config?offline=1" >/dev/null
xcrun simctl launch --console-pty --terminate-running-process "$SIM" "$BUNDLE_ID" \
  -FeedMeURL "http://localhost:$APP_PORT/index.html" -FeedMeAuthTest "http://127.0.0.1:$HA_PORT" -FeedMeAuthClientTest YES \
  -haPublicClientID "$PUBLIC" -FeedMeAuthCancelAfter 6 -FeedMeAuthTryOther YES \
  -FeedMeAuthBypass "$([ "${AUTH_BYPASS:-0}" = 1 ] && echo YES || echo NO)" > "$WORK/console-client.log" 2>&1 &
L=$!
for _ in $(seq 1 90); do grep -q "SELFTEST-AUTH client-done" "$WORK/console-client.log" && break; sleep 1; done
kill $L 2>/dev/null || true; xcrun simctl terminate "$SIM" "$BUNDLE_ID" 2>/dev/null || true
grep -o "SELFTEST-AUTH client.*" "$WORK/console-client.log" || { echo "client_id case: no output; see $WORK/console-client.log"; exit 1; }
python3 - "$WORK/console-client.log" "$PUBLIC" "$LOCAL" <<'PY'
import json, re, sys
log, public, local = open(sys.argv[1]).read(), sys.argv[2], sys.argv[3]
m = re.search(r'SELFTEST-AUTH client-choice (\{.*\})', log); r = json.loads(m.group(1)) if m else {}
ml = r.get('mockLog', []); bad = []
def check(ok, what):
    if not ok: bad.append(what)
check(r.get('first') == local and r.get('firstOffered') == 1, 'first sign-in: public refused, the other method offered, signed in with HA-local')
check(sum(l.startswith('authorize refused ' + public) for l in ml) == 1, 'HA refused the public client_id once')
check(r.get('second') == local and r.get('secondOffered') == 1, 'second sign-in: HA-local first, nothing offered')
check(sum(l.startswith('authorize ' + local) for l in ml) == 2, 'HA-local authorized twice')
print('client_id checks: ' + ('all passed' if not bad else 'FAILED: ' + '; '.join(bad)))
sys.exit(1 if bad else 0)
PY
