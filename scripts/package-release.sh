#!/bin/bash
# Packages Folio.app into distributable DMG + ZIP + SHA256SUMS.txt under build/release/.
#   scripts/package-release.sh
#   VERSION=1.0.0 ARCH_LABEL=arm64 scripts/package-release.sh
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-1.1.0}"
UNIVERSAL="${UNIVERSAL:-1}" scripts/build-app.sh

APP="build/Folio.app"
OUT="build/release"
rm -rf "$OUT"
mkdir -p "$OUT"

ARCHS=$(lipo -archs "$APP/Contents/MacOS/Folio")
if [[ "$ARCHS" == *"arm64"* && "$ARCHS" == *"x86_64"* ]]; then
  ARCH_LABEL="${ARCH_LABEL:-universal}"
else
  ARCH_LABEL="${ARCH_LABEL:-$(echo "$ARCHS" | tr ' ' '-')}"
fi

BASE="Folio-${VERSION}-macOS-${ARCH_LABEL}"
ZIP_PATH="$OUT/${BASE}.zip"
DMG_PATH="$OUT/${BASE}.dmg"

# 1. ZIP archive (preserves macOS bundle resources & code signature)
ditto -c -k --sequesterRsrc --keepParent "$APP" "$ZIP_PATH"

# 2. Compressed DMG with Applications drop link
DMG_STAGE="$OUT/dmg-stage"
rm -rf "$DMG_STAGE"
mkdir -p "$DMG_STAGE"
ditto "$APP" "$DMG_STAGE/Folio.app"
ln -s /Applications "$DMG_STAGE/Applications"
hdiutil create -volname "Folio ${VERSION}" -srcfolder "$DMG_STAGE" \
  -ov -format UDZO -imagekey zlib-level=9 "$DMG_PATH" >/dev/null
rm -rf "$DMG_STAGE"

# 3. SHA-256 checksums
(cd "$OUT" && shasum -a 256 "${BASE}.dmg" "${BASE}.zip" > SHA256SUMS.txt)

ls -lh "$OUT"
cat "$OUT/SHA256SUMS.txt"
