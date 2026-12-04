#!/bin/bash
# Build Feed Me for a connected iPhone and install it. The phone must be unlocked, paired with this Mac, and in
# Developer Mode. With a free Apple ID (personal team) the install expires after 7 days: run this again.
# Usage: ios/scripts/install-device.sh [device-id]   (default: the first paired physical iPhone)
set -euo pipefail
cd "$(dirname "$0")/.."
DEV=${1:-$(xcrun devicectl list devices 2>/dev/null | awk '/physical/ && /available/ { for (i=1;i<=NF;i++) if ($i ~ /^[0-9A-F]{8}-[0-9A-F]{16}$/) { print $i; exit } }')}
[ -n "$DEV" ] || { echo "No paired iPhone found (xcrun devicectl list devices)" >&2; exit 1; }
DD=${TMPDIR:-/tmp}/feedme-device
xcodebuild -project FeedMe.xcodeproj -scheme FeedMe -configuration Release -destination "id=$DEV" \
  -derivedDataPath "$DD" -allowProvisioningUpdates build -quiet
APP="$DD/Build/Products/Release-iphoneos/FeedMe.app"
xcrun devicectl device install app --device "$DEV" "$APP"
security cms -D -i "$APP/embedded.mobileprovision" 2>/dev/null | plutil -extract ExpirationDate raw -o - - | sed 's/^/Install expires: /'
xcrun devicectl device process launch --device "$DEV" dev.garage.feedme >/dev/null 2>&1 || echo "Installed; open Feed Me on the phone (it was locked)."
