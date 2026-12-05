#!/bin/bash
# Builds Liang.app and installs it into /Applications, then starts it there.
# An installed copy already there goes to the Trash first.
#   scripts/install.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TARGET="/Applications/Liang.app"

"$ROOT/scripts/bundle.sh" release >/dev/null
pkill -x Liang 2>/dev/null && sleep 1 || true
if [ -d "$TARGET" ]; then
  mv "$TARGET" "$HOME/.Trash/Liang $(date +%Y%m%d-%H%M%S).app"
fi
ditto "$ROOT/build/Liang.app" "$TARGET"
open "$TARGET"
echo "$TARGET"
