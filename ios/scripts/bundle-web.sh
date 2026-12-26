#!/bin/bash
# Xcode build phase "Bundle web page": copy the app page (index.html, core.js, pair.js, hubs.js, app.js, app.css) and icon from
# the repo root into FeedMe.app/web/, which AppScheme serves as feedme-app://app/, stamping the version meta with the
# app's version and build. Inputs and outputs are listed in the build phase, so Xcode reruns it only when one changes.
# (The app target has ENABLE_USER_SCRIPT_SANDBOXING = NO: this script isn't sandboxed, and the lists don't restrict it.)
set -euo pipefail
SRC="$SRCROOT/.."
DEST="$TARGET_BUILD_DIR/$UNLOCALIZED_RESOURCES_FOLDER_PATH/web"
VERSION="$MARKETING_VERSION ($CURRENT_PROJECT_VERSION)"
mkdir -p "$DEST"
cp "$SRC/icon.svg" "$SRC/core.js" "$SRC/pair.js" "$SRC/hubs.js" "$SRC/app.js" "$SRC/app.css" "$DEST/"
sed "s/<meta name=\"feedme-version\" content=\"dev\">/<meta name=\"feedme-version\" content=\"$VERSION\">/" "$SRC/index.html" > "$DEST/index.html"
grep -q "content=\"$VERSION\"" "$DEST/index.html" || { echo "error: bundle-web.sh: couldn't stamp the version meta in index.html" >&2; exit 1; }
