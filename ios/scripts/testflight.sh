#!/bin/bash
# Archive Feed Me (Release) and upload it to App Store Connect for TestFlight.
# Needs the paid Apple Developer Program and an app record for the bundle ID: see docs/app-store.md.
#
# Usage: ios/scripts/testflight.sh [--export-only [--skip-gate]] [--build N]
#   --export-only  archive and export an .ipa locally, no upload (a check that signing works); uncommitted
#                  changes are allowed (with a warning)
#   --skip-gate    with --export-only only: don't run the release gate first
#   --build N      build number (default: the time now, YYYYMMDDHHMM, so every upload is unique)
# Before archiving it runs the release gate (ios/scripts/release-gate.sh; its SIM, WORK and port variables pass
# through) and stops if a check fails. An upload needs a clean checkout; after it, the commit is tagged
# build-<N> and the tag pushed to origin, so each TestFlight build can be traced to its commit.
# DRY_RUN=1 does everything up to and including the gate, then stops before xcodebuild archive.
#
# Signs in with an App Store Connect API key when these are set (all three), otherwise with the
# account signed in to Xcode (Settings → Accounts):
#   ASC_KEY_ID      the key's ID, e.g. 2X9R4HXF34
#   ASC_ISSUER_ID   the issuer ID shown above the keys list
#   ASC_KEY_PATH    path to the downloaded AuthKey_<id>.p8
set -euo pipefail
cd "$(dirname "$0")/.."

MODE=upload
SKIP_GATE=0
BUILD=$(date +%Y%m%d%H%M)
while [ $# -gt 0 ]; do
  case "$1" in
    --export-only|--dry-run) MODE=export ;;
    --skip-gate) SKIP_GATE=1 ;;
    --build) BUILD=${2:?--build needs a number}; shift ;;
    -h|--help) sed -n '2,21p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
  shift
done

die() { printf '\nError: %s\n' "$1" >&2; shift; for l in "$@"; do printf '  %s\n' "$l" >&2; done; exit 1; }

# --- preflight -------------------------------------------------------------------------------------
command -v xcodebuild >/dev/null || die "xcodebuild not found." "Install Xcode, then: sudo xcode-select -s /Applications/Xcode.app"
[[ "$BUILD" =~ ^[0-9]+$ ]] || die "The build number must be digits only (got '$BUILD')."
[ "$SKIP_GATE" = 1 ] && [ "$MODE" = upload ] && die "--skip-gate only goes with --export-only: every upload runs the release gate."

AUTH=()
if [ -n "${ASC_KEY_ID:-}${ASC_ISSUER_ID:-}${ASC_KEY_PATH:-}" ]; then
  [ -n "${ASC_KEY_ID:-}" ] && [ -n "${ASC_ISSUER_ID:-}" ] && [ -n "${ASC_KEY_PATH:-}" ] ||
    die "Set all three of ASC_KEY_ID, ASC_ISSUER_ID and ASC_KEY_PATH, or none of them."
  [ -f "$ASC_KEY_PATH" ] || die "API key file not found: $ASC_KEY_PATH"
  AUTH=(-authenticationKeyPath "$ASC_KEY_PATH" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
  AUTH_DESC="App Store Connect API key $ASC_KEY_ID"
else
  AUTH_DESC="the Apple ID signed in to Xcode"
fi

# stderr is kept: with set -e a failure here used to end the script with no message at all
SETTINGS=$(xcodebuild -project FeedMe.xcodeproj -scheme FeedMe -configuration Release \
  -destination generic/platform=iOS -showBuildSettings 2>&1) ||
  die "xcodebuild -showBuildSettings failed, so the team, bundle ID and version can't be read. Its last lines:" \
    "$(tail -8 <<<"$SETTINGS")"
setting() { awk -v k="$1" '$1 == k && $2 == "=" { sub(/^[^=]*= /, ""); print; exit }' <<<"$SETTINGS"; }
TEAM=$(setting DEVELOPMENT_TEAM)
BUNDLE=$(setting PRODUCT_BUNDLE_IDENTIFIER)
VERSION=$(setting MARKETING_VERSION)
[ -n "$TEAM" ] || die "No DEVELOPMENT_TEAM in the build settings." "Set it in ios/Config/Base.xcconfig (or Local.xcconfig)."
# The widgets and the share extension (and their App Group) are what App Review sees beyond the web page: never
# upload a build without them. --export-only still runs, with a warning, so the free team can check signing.
EXT=$(setting FEEDME_EXTENSIONS)
if [ "$EXT" != YES ]; then
  EXT_MSG=("FEEDME_EXTENSIONS is ${EXT:-not set}, so this build would have no widgets and no \"Add to Feed Me\"."
    "Set FEEDME_EXTENSIONS = YES in ios/Config/Base.xcconfig (and don't override it to NO in Local.xcconfig; needs the paid team: docs/app-store.md, Part 1, step 1).")
  [ "$MODE" = upload ] && die "${EXT_MSG[@]}"
  printf 'Warning: %s\n  %s\n  Continuing (--export-only): this build must not be uploaded.\n' "${EXT_MSG[0]}" "${EXT_MSG[1]}" >&2
fi

# When authenticating via Xcode's signed-in Apple ID (not an API key), check whether Xcode's cached team table
# marks this team as a free personal team. Newer Xcode versions leave IDEProvisioningTeamByIdentifier empty ({}),
# so skip the missing-team warning when no teamID entries are present at all.
FREE=""
if [ ${#AUTH[@]} -eq 0 ]; then
  XCODE_TEAMS=$(defaults read com.apple.dt.Xcode IDEProvisioningTeamByIdentifier 2>/dev/null || true)
  if grep -q 'teamID' <<<"$XCODE_TEAMS"; then
    FREE=$(awk -v t="$TEAM" '
      /\{/ { f = ""; tid = "" }
      /isFreeProvisioningTeam/ { f = ($3 ~ /^1/) ? 1 : 0 }
      /teamID/ { gsub(/[ ";]/, "", $3); tid = $3 }
      /\}/ {
        if (tid == t) {
          if (f == 0) paid = 1
          else if (f == 1) free = 1
          seen = 1
        }
        f = ""; tid = ""
      }
      END {
        if (paid) print 0
        else if (free) print 1
        else if (seen) print 0
      }' <<<"$XCODE_TEAMS")
    if [ -z "$FREE" ]; then
      echo "Warning: team $TEAM isn't among the teams signed in to Xcode; signing may fail (Xcode → Settings → Accounts)." >&2
    fi
  fi
fi
if [ "$FREE" = 1 ]; then
  FREE_MSG=("Team $TEAM is a free personal team (Xcode → Settings → Accounts). Free teams can't create"
    "App Store Connect apps, distribution certificates or TestFlight builds."
    "1. Enroll in the Apple Developer Program as an individual: https://developer.apple.com/programs/enroll/"
    "2. Refresh Xcode → Settings → Accounts and ensure the paid team ID is set in ios/Config/Base.xcconfig (DEVELOPMENT_TEAM)."
    "3. Follow docs/app-store.md (app record, API key), then run this again."
    "Until then, ios/scripts/install-device.sh installs on a paired iPhone (expires after 7 days).")
  [ "$MODE" = upload ] && die "${FREE_MSG[@]}"
  printf 'Warning: %s\n  %s\n  %s\n' "${FREE_MSG[0]}" "${FREE_MSG[1]}" \
    "The archive should work; the App Store export is expected to fail. Continuing (--export-only)." >&2
fi
DIRTY=$(git status --porcelain 2>/dev/null || true)
if [ -n "$DIRTY" ]; then
  [ "$MODE" = upload ] && die "The checkout has uncommitted changes, so this build couldn't be traced to a commit:" \
    "$(head -10 <<<"$DIRTY")" "Commit them (or set them aside), or use --export-only to build them without uploading."
  echo "Warning: the checkout has uncommitted changes; they go into this build (--export-only)." >&2
fi
COMMIT=$(git rev-parse HEAD 2>/dev/null || echo unknown)
TAG=build-$BUILD
if [ "$MODE" = upload ] && git rev-parse -q --verify "refs/tags/$TAG" >/dev/null; then
  die "The tag $TAG already exists: that build number was used. Pick another with --build."
fi

echo "Feed Me $VERSION ($BUILD), $BUNDLE, team $TEAM, extensions ${EXT:-NO}, signing in with $AUTH_DESC"
echo "Commit: ${COMMIT:0:7}"

# --- release gate ----------------------------------------------------------------------------------
if [ "$SKIP_GATE" = 1 ]; then
  echo "Warning: --skip-gate: the release gate was not run; this build must not be uploaded." >&2
else
  echo "Running the release gate (ios/scripts/release-gate.sh) …"
  scripts/release-gate.sh || die "The release gate failed (see its summary above). Nothing was archived or uploaded."
  # the gate takes a while: make sure what it checked is still what gets archived
  [ "$(git rev-parse HEAD 2>/dev/null || echo unknown)" = "$COMMIT" ] && [ "$(git status --porcelain 2>/dev/null || true)" = "$DIRTY" ] ||
    die "The checkout changed while the release gate ran. Run this again."
fi

if [ "${DRY_RUN:-0}" = 1 ]; then
  echo
  echo "DRY_RUN=1: stopping before xcodebuild archive. Nothing was archived, uploaded or tagged."
  [ "$MODE" = upload ] && echo "Without DRY_RUN this would archive, upload build $BUILD and tag ${COMMIT:0:7} as $TAG."
  exit 0
fi

OUT=build/testflight/$BUILD
ARCHIVE=$OUT/FeedMe.xcarchive
OPTS=$OUT/ExportOptions.plist
rm -rf "$OUT"; mkdir -p "$OUT"
cp scripts/ExportOptions.plist "$OPTS"
plutil -replace teamID -string "$TEAM" "$OPTS"
[ "$MODE" = export ] && plutil -replace destination -string export "$OPTS"

# --- archive ---------------------------------------------------------------------------------------
echo "Archiving → ios/$ARCHIVE"
xcodebuild -project FeedMe.xcodeproj -scheme FeedMe -configuration Release -destination generic/platform=iOS \
  -archivePath "$ARCHIVE" -derivedDataPath build/testflight/dd -allowProvisioningUpdates ${AUTH[@]+"${AUTH[@]}"} \
  CURRENT_PROJECT_VERSION="$BUILD" archive -quiet ||
  die "Archive failed (see the xcodebuild output above)." \
    "Signing errors usually mean the team in ios/Config/Base.xcconfig isn't signed in to Xcode, or the" \
    "bundle ID $BUNDLE isn't registered to that team yet (docs/app-store.md, step 2)."

# --- export / upload -------------------------------------------------------------------------------
if [ "$MODE" = export ]; then echo "Exporting for App Store Connect → ios/$OUT (no upload)"
else echo "Exporting and uploading to App Store Connect"; fi
set +e
xcodebuild -exportArchive -archivePath "$ARCHIVE" -exportPath "$OUT" -exportOptionsPlist "$OPTS" \
  -allowProvisioningUpdates ${AUTH[@]+"${AUTH[@]}"} 2>&1 | tee "$OUT/export.log"
RC=${PIPESTATUS[0]}
set -e
if [ "$RC" -ne 0 ]; then
  if [ "$FREE" = 1 ]; then
    die "Export failed, as expected for a free personal team: App Store export needs an Apple Distribution" \
      "certificate and an App Store profile, which only the paid Developer Program provides." \
      "The archive itself is fine: ios/$ARCHIVE" "${FREE_MSG[@]:2}" "Full log: ios/$OUT/export.log"
  fi
  die "Export failed. Full log: ios/$OUT/export.log" \
    "Common causes: no app record in App Store Connect for $BUNDLE; build $BUILD already uploaded" \
    "(use a new --build); the API key lacks the App Manager or Admin role; agreements pending in App Store Connect."
fi

if [ "$MODE" = export ]; then
  echo
  echo "Exported ios/$OUT/FeedMe.ipa (build $BUILD). Nothing was uploaded."
  echo "Run without --export-only to upload."
  exit 0
fi

# which commit made this build: a tag, pushed (the upload is done, so a failure here only warns)
if git tag -a "$TAG" "$COMMIT" -m "TestFlight build $BUILD (Feed Me $VERSION)" && git push origin "refs/tags/$TAG"; then
  TAGGED="Tagged ${COMMIT:0:7} as $TAG and pushed the tag."
else
  TAGGED="Warning: couldn't tag or push $TAG. Do it by hand: git tag -a $TAG $COMMIT -m 'TestFlight build $BUILD' && git push origin $TAG"
fi

cat <<EOF

Uploaded Feed Me $VERSION build $BUILD.
$TAGGED
Next:
  1. App Store Connect → Apps → Feed Me Reader → TestFlight. The build shows "Processing" for 5 to 30 minutes;
     you get an email when it's ready.
  2. Internal testers in the group see it automatically (turn on automatic distribution for the group
     once, or add the build to the group by hand).
  3. On each phone, the TestFlight app → Feed Me Reader → Install / Update.
  This build stops opening after 90 days: upload a new one well before then (docs/app-store.md).
EOF
