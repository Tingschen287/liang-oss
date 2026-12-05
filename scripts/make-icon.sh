#!/bin/bash
# Draws the logo from the mark's own strokes:
#   Assets/AppIcon.icns         the app icon bundle.sh packs
#   design/logo/final/          the final logo in SVG, PDF and PNG
#   scripts/make-icon.sh
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$(mktemp -d)"

swiftc -O -o "$WORK/make-icon" "$ROOT/scripts/icon/main.swift" "$ROOT/Sources/LiangUI/Mark/MarkGeometry.swift"
"$WORK/make-icon" iconset "$WORK/AppIcon.iconset"
mkdir -p "$ROOT/Assets" "$ROOT/design/logo/final"
iconutil -c icns "$WORK/AppIcon.iconset" -o "$ROOT/Assets/AppIcon.icns"
cp "$ROOT/Assets/AppIcon.icns" "$ROOT/design/logo/final/liang-icon.icns"
"$WORK/make-icon" export "$ROOT/design/logo/final"
echo "$ROOT/Assets/AppIcon.icns, $ROOT/design/logo/final  (scratch in $WORK)"
