#!/bin/bash
# Packages Folio.app into distributable DMG + ZIP + SHA256SUMS.txt under build/release/.
#   scripts/package-release.sh
#   VERSION=1.2.2 scripts/package-release.sh
set -euo pipefail
cd "$(dirname "$0")/.."

[[ "${BUNDLE_ID:-app.folio.mac}" == app.folio.mac ]] || { echo "Folio releases require app.folio.mac." >&2; exit 1; }
export VERSION="${VERSION:-$(cat VERSION)}"
[[ "${ARCH_LABEL:-universal}" == universal && "${UNIVERSAL:-1}" == 1 ]] || { echo "Folio releases must be universal." >&2; exit 1; }
UNIVERSAL=1 scripts/build-app.sh

APP="build/Folio.app"
scripts/check-update-identity.sh "$APP"
OUT="build/release"
rm -rf "$OUT"
mkdir -p "$OUT"

BASE="Folio-${VERSION}-macOS-universal"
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
