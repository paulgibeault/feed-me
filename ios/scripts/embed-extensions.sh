#!/bin/bash
# The app target's "Embed extensions" build phase: puts the widget and share extensions (built and signed by their
# own targets) into FeedMe.app/PlugIns when FEEDME_EXTENSIONS is YES (Config/Base.xcconfig), and leaves them out
# otherwise. A copy-files phase can't be switched by a build setting, and with the extensions off they are built
# unsigned (a free personal team has no profile for them), which Xcode refuses to embed.
# Usage (from Xcode): embed-extensions.sh <target>…
set -euo pipefail
dest="$TARGET_BUILD_DIR/$PLUGINS_FOLDER_PATH"
for name in "$@"; do
  rm -rf "$dest/$name.appex"
  [ "${FEEDME_EXTENSIONS:-NO}" = YES ] || continue
  mkdir -p "$dest"
  ditto "$BUILT_PRODUCTS_DIR/$name.appex" "$dest/$name.appex"
done
if [ "${FEEDME_EXTENSIONS:-NO}" != YES ]; then rmdir "$dest" 2>/dev/null || true; fi
