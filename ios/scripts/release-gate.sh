#!/bin/bash
# The release gate: every check that must pass before a TestFlight upload, in one command, stopping at the first
# failure. testflight.sh runs it before archiving. Local only (no CI): run it on the commit you'll upload.
#   - npm ci, if node_modules is missing
#   - scripts/check-site.py and scripts/check-listing.py
#   - the web checks in WebKit: npm run check:dedup, check:extract, check:sanitize, check:parse, check:storage,
#     check:sync, check:home
#   - ios/scripts/check-release.sh, selftest-sim.sh (with nativetest-sim.sh), sharetest-sim.sh, uitest-sim.sh,
#     authtest-sim.sh
# Prints a summary at the end (each step, pass/FAIL/skipped, and how long it took) and exits non-zero if a step failed.
# Each step's output is shown and also kept in $WORK/logs/<step>.log.
# No internet needed (#46): the simulator steps run the app in its no-internet mode (FeedMe/OfflineGuard.swift: only
# loopback addresses), and the web checks abort or never make outside requests. The internet smoke test is separate:
# NETWORK=1 ios/scripts/selftest-sim.sh (docs/app-store.md, the by-hand table).
#
# Usage: ios/scripts/release-gate.sh [--quick] ["iPhone 16 Pro Max"]
#   --quick   only the JS and Python checks (a minute or two; no Xcode, no simulator)
# The simulator, ports and work folder can be set, so the gate can run beside other self-tests (on another simulator):
#   SIM                 simulator name or id (default iPhone 16 Pro Max; the argument wins)
#   WORK                work folder; each script gets a subfolder (default $TMPDIR/feedme-gate)
#   APP_PORT            serves index.html, for selftest-sim.sh and authtest-sim.sh (default 8093)
#   MEDIA_PORT          the self-test's media server, and sharetest-sim.sh's pages (default 8094)
#   UITEST_MEDIA_PORT   uitest-sim.sh's fixture server (default 8099)
#   HA_PORT             authtest-sim.sh's mock Home Assistant (default 8096)
set -uo pipefail
cd "$(dirname "$0")/../.."
ROOT=$(pwd)

QUICK=0
while [ $# -gt 0 ]; do
  case "$1" in
    --quick) QUICK=1 ;;
    -h|--help) sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
    *) SIM=$1 ;;
  esac
  shift
done
SIM=${SIM:-iPhone 16 Pro Max}
WORK=${WORK:-${TMPDIR:-/tmp}/feedme-gate}; WORK=${WORK%/}
APP_PORT=${APP_PORT:-8093}; MEDIA_PORT=${MEDIA_PORT:-8094}
UITEST_MEDIA_PORT=${UITEST_MEDIA_PORT:-8099}; HA_PORT=${HA_PORT:-8096}
LOGS="$WORK/logs"; mkdir -p "$LOGS"

NAMES=(); RESULTS=(); TIMES=()
FAILED=""
# step NAME COMMAND...: runs it unless an earlier step failed (then it's recorded as skipped)
step() {
  local name=$1; shift
  NAMES+=("$name")
  if [ -n "$FAILED" ]; then RESULTS+=(skipped); TIMES+=(""); return; fi
  printf '\n==> %s\n' "$name"
  local t0=$SECONDS rc
  ( "$@" ) 2>&1 | tee "$LOGS/$name.log"
  rc=${PIPESTATUS[0]}
  TIMES+=("$((SECONDS - t0))s")
  if [ "$rc" -eq 0 ]; then RESULTS+=(pass); else RESULTS+=("FAIL (exit $rc)"); FAILED=$name; fi
}

summary() {
  printf '\n==== release gate summary (%s, %s%s) ====\n' "$(git rev-parse --short HEAD 2>/dev/null || echo '?')" \
    "$([ $QUICK = 1 ] && echo 'quick: JS and Python only' || echo "full, on $SIM")" \
    "$([ -n "$(git status --porcelain 2>/dev/null)" ] && echo ', uncommitted changes' || true)"
  local i
  for i in "${!NAMES[@]}"; do printf '  %-26s %-14s %s\n' "${NAMES[$i]}" "${RESULTS[$i]}" "${TIMES[$i]}"; done
  if [ -n "$FAILED" ]; then
    printf 'release gate: FAILED at %s (log: %s/%s.log)\n' "$FAILED" "$LOGS" "$FAILED"; return 1
  fi
  printf 'release gate: all passed (%ss)\n' "$SECONDS"
}

# --- JS and Python -----------------------------------------------------------------------------------
npm_ci() { [ -d "$ROOT/node_modules/playwright" ] && { echo "node_modules present"; return 0; }; npm ci; }
step npm-ci npm_ci
step check-site python3 scripts/check-site.py
step check-listing python3 scripts/check-listing.py
for c in dedup extract sanitize parse storage sync home hubs; do
  step "check-$c" npm run --silent "check:$c"
done

# --- native, in the simulator ------------------------------------------------------------------------
if [ $QUICK = 0 ]; then
  step check-release env WORK="$WORK/release" ios/scripts/check-release.sh "$SIM"
  step selftest-sim env WORK="$WORK/selftest" APP_PORT="$APP_PORT" MEDIA_PORT="$MEDIA_PORT" \
    ios/scripts/selftest-sim.sh "$SIM"
  step sharetest-sim env WORK="$WORK/sharetest" MEDIA_PORT="$MEDIA_PORT" ios/scripts/sharetest-sim.sh "$SIM"
  step uitest-sim env WORK="$WORK/uitest" MEDIA_PORT="$UITEST_MEDIA_PORT" ios/scripts/uitest-sim.sh "$SIM"
  step authtest-sim env WORK="$WORK/authtest" APP_PORT="$APP_PORT" HA_PORT="$HA_PORT" \
    ios/scripts/authtest-sim.sh "$SIM"
fi

summary
