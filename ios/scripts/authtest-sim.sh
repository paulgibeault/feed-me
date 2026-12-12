#!/bin/bash
# Home Assistant in the app, against a mock HA (scripts/mock_ha.py): no HA, adopting the web app's sign-in, sync,
# REST through the app, sign-out (revoke), sign-in through the sign-in sheet (PKCE, client_id page checked like HA
# does), "Don't sync on this phone", disconnect. Prints the SELFTEST-AUTH lines (FeedMe/AuthSelfTest.swift).
# Usage: ios/scripts/authtest-sim.sh ["iPhone 16 Pro"]   (AUTH_BYPASS=1 skips the system sheet)
set -euo pipefail
cd "$(dirname "$0")/../.."
SIM=${1:-iPhone 16 Pro}
WORK=${WORK:-${TMPDIR:-/tmp}/feedme-authtest}; mkdir -p "$WORK"
APP_PORT=${APP_PORT:-8095}; HA_PORT=${HA_PORT:-8096}

python3 serve.py $APP_PORT >/dev/null 2>&1 & P1=$!
python3 ios/scripts/mock_ha.py $HA_PORT --expires-in ${EXPIRES_IN:-1800} & P2=$!
trap 'kill $P1 $P2 2>/dev/null || true' EXIT

xcodebuild -project ios/FeedMe.xcodeproj -scheme FeedMe -destination "platform=iOS Simulator,name=$SIM" \
  -derivedDataPath "$WORK/dd" build -quiet
xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" -b >/dev/null
xcrun simctl uninstall "$SIM" dev.garage.feedme 2>/dev/null || true # fresh page storage (the app resets its Keychain item)
xcrun simctl install "$SIM" "$WORK/dd/Build/Products/Debug-iphonesimulator/FeedMe.app"

# the mock HA's sign-in page: Feed Me's own index.html, which must declare the feedme:// redirect in its first 10 kB
xcrun simctl launch --console-pty --terminate-running-process "$SIM" dev.garage.feedme \
  -FeedMeURL "http://localhost:$APP_PORT/index.html" -FeedMeAuthTest "http://127.0.0.1:$HA_PORT" \
  -haClientID "http://localhost:$APP_PORT/index.html" -FeedMeAuthBypass "$([ "${AUTH_BYPASS:-0}" = 1 ] && echo YES || echo NO)" \
  > "$WORK/console.log" 2>&1 &
L=$!
for _ in $(seq 1 150); do grep -q "SELFTEST-AUTH done" "$WORK/console.log" && break; sleep 1; done
xcrun simctl io "$SIM" screenshot "$WORK/screen.png" >/dev/null 2>&1 || true
kill $L 2>/dev/null || true
grep -o "SELFTEST-AUTH.*" "$WORK/console.log" || { echo "no SELFTEST-AUTH output; see $WORK/console.log"; exit 1; }
grep -q "SELFTEST-AUTH done" "$WORK/console.log" || { echo "auth self-test did not finish"; exit 1; }
echo "screenshot: $WORK/screen.png"
