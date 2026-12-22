#!/bin/bash
# Publish site/ (support page, privacy policy, YouTube player page) to GitHub Pages: it becomes the root of the
# gh-pages branch, which Pages serves at https://paulgibeault.github.io/feed-me/. Publishes the committed site/ of HEAD.
# Usage: site/publish.sh
set -euo pipefail
cd "$(dirname "$0")/.."
git diff --quiet HEAD -- site || { echo "site/ has uncommitted changes; commit them first" >&2; exit 1; }
python3 scripts/check-site.py || { echo "check-site.py failed; nothing was published" >&2; exit 1; }
TREE=$(git rev-parse "HEAD:site")
PARENT=$(git rev-parse -q --verify origin/gh-pages 2>/dev/null || true)
COMMIT=$(git commit-tree "$TREE" ${PARENT:+-p "$PARENT"} -m "Publish site/ from $(git rev-parse --short HEAD)")
git push origin "$COMMIT:refs/heads/gh-pages"
echo "Published; GitHub Pages updates https://paulgibeault.github.io/feed-me/ within a minute or two."
