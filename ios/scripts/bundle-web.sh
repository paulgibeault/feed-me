#!/bin/bash
# Xcode build phase "Bundle web page": copy the web app from the repo root (index.html stays the single source) into
# FeedMe.app/web/, which AppScheme serves as feedme-app://app/. Stamps the version meta the way deploy-ha.sh does for
# the web, with the app's version and build. Inputs and outputs are listed in the build phase (script sandboxing).
set -euo pipefail
SRC="$SRCROOT/.."
DEST="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/web"
VERSION="$MARKETING_VERSION ($CURRENT_PROJECT_VERSION)"
mkdir -p "$DEST"
cp "$SRC/manifest.webmanifest" "$SRC/icon.svg" "$SRC/icon-180.png" "$SRC/icon-192.png" "$SRC/icon-512.png" "$SRC/icon-maskable-512.png" "$DEST/"
sed "s/<meta name=\"feedme-version\" content=\"dev\">/<meta name=\"feedme-version\" content=\"$VERSION\">/" "$SRC/index.html" > "$DEST/index.html"
grep -q "content=\"$VERSION\"" "$DEST/index.html" || { echo "error: bundle-web.sh: couldn't stamp the version meta in index.html" >&2; exit 1; }
