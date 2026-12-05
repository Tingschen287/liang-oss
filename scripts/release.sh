#!/bin/bash
# Builds the tagged version as a universal Liang.app and zips it for sharing:
#   git tag v0.1.0 && scripts/release.sh      # → build/Liang-v0.1.0.zip
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TAG="$(git -C "$ROOT" describe --tags --exact-match 2>/dev/null)" || { echo "Tag this commit first (git tag vX.Y.Z)." >&2; exit 1; }
[ -z "$(git -C "$ROOT" status --porcelain)" ] || { echo "Commit or stash changes first: a release is the tagged commit as is." >&2; exit 1; }

ARCHS="arm64 x86_64" "$ROOT/scripts/bundle.sh" release >/dev/null
ZIP="$ROOT/build/Liang-$TAG.zip"
ditto -c -k --sequesterRsrc --keepParent "$ROOT/build/Liang.app" "$ZIP"
echo "$ZIP"
lipo -archs "$ROOT/build/Liang.app/Contents/MacOS/Liang"
shasum -a 256 "$ZIP"
