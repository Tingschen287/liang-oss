#!/bin/bash
# Builds Liang.app from the SwiftPM products: build/Liang.app
#   scripts/bundle.sh                              # release build, this Mac's arch
#   scripts/bundle.sh debug                        # debug build
#   ARCHS="arm64 x86_64" scripts/bundle.sh         # universal, as scripts/release.sh builds
set -euo pipefail

CONFIG="${1:-release}"
ARCHS="${ARCHS:-}"
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="$ROOT/build/Liang.app"
# The version is the latest tag (v0.1.0 → 0.1.0); the build, the commit count.
TAG="$(git -C "$ROOT" describe --tags --abbrev=0 2>/dev/null || echo v0.0.0)"
VERSION="${TAG#v}"
BUILD="$(git -C "$ROOT" rev-list --count HEAD 2>/dev/null || echo 0)"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
if [ -z "$ARCHS" ]; then
  swift build -c "$CONFIG" --package-path "$ROOT" --product Liang
  BIN="$(swift build -c "$CONFIG" --package-path "$ROOT" --show-bin-path)"
  cp "$BIN/Liang" "$APP/Contents/MacOS/Liang"
else
  SLICES=()
  for ARCH in $ARCHS; do
    swift build -c "$CONFIG" --package-path "$ROOT" --product Liang --arch "$ARCH"
    BIN="$(swift build -c "$CONFIG" --package-path "$ROOT" --arch "$ARCH" --show-bin-path)"
    SLICES+=("$BIN/Liang")
  done
  lipo -create -output "$APP/Contents/MacOS/Liang" "${SLICES[@]}"
fi
# SwiftPM resource bundles (the built-in provider definitions, crypto's privacy manifest).
for bundle in "$BIN"/*.bundle; do
  cp -R "$bundle" "$APP/Contents/Resources/"
done
# The icon, drawn by scripts/make-icon.sh.
cp "$ROOT/Assets/AppIcon.icns" "$APP/Contents/Resources/AppIcon.icns"
# The data layer is ClaudeBar's (Apache-2.0): its license and notice travel with the app.
cp "$ROOT/LICENSE" "$ROOT/NOTICE" "$APP/Contents/Resources/"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>com.tingschen.liang</string>
  <key>CFBundleName</key><string>Liang</string>
  <key>CFBundleDisplayName</key><string>Liang 量</string>
  <key>CFBundleExecutable</key><string>Liang</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$BUILD</string>
  <key>LSMinimumSystemVersion</key><string>15.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Ad-hoc signature: enough to run on this Mac; not for distribution.
codesign --force --deep --sign - "$APP" >/dev/null
echo "$APP"
