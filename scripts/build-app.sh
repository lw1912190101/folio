#!/bin/bash
# Builds build/Folio.app.
#   scripts/build-app.sh                 release build, signed with a Developer ID if one exists (else ad-hoc)
#   SIGN_IDENTITY=- scripts/build-app.sh force ad-hoc signing
#   BUNDLE_ID=com.me.folio scripts/...   custom bundle identifier
#   UNIVERSAL=1 scripts/build-app.sh     universal binary (arm64 + x86_64)
#   RELEASE=1 scripts/build-app.sh       universal binary + secure timestamp (when using Developer ID)
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="${VERSION:-1.2.0}"
BUNDLE_ID="${BUNDLE_ID:-app.folio.mac}"
BUILD="${BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
APP=build/Folio.app

ARGS=(-c release)
[[ "${RELEASE:-0}" == 1 || "${UNIVERSAL:-0}" == 1 ]] && ARGS+=(--arch arm64 --arch x86_64)

# macOS 27 CommandLineTools (without full Xcode) omits SwiftUIMacros needed by MacOSX27.sdk.
# Fall back to an installed MacOSX26*.sdk + native build system when that happens.
if [[ -z "${SDKROOT:-}" ]]; then
  DEV_DIR=$(xcode-select -p 2>/dev/null || true)
  if [[ "$DEV_DIR" == "/Library/Developer/CommandLineTools" ]] \
     && [[ ! -f "$DEV_DIR/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]]; then
    FALLBACK_SDK=$(ls -d "$DEV_DIR"/SDKs/MacOSX26*.sdk 2>/dev/null | sort -V | tail -1 || true)
    if [[ -n "$FALLBACK_SDK" ]]; then
      export SDKROOT="$FALLBACK_SDK"
      ARGS+=(--build-system native)
      echo "using fallback SDK: $SDKROOT"
    fi
  fi
fi

swift build "${ARGS[@]}"
BIN="$(swift build "${ARGS[@]}" --show-bin-path)/Folio"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources/Effects"
cp "$BIN" "$APP/Contents/MacOS/Folio"
cp Effects/*.metal "$APP/Contents/Resources/Effects/"
cp -R Artwork "$APP/Contents/Resources/"
cp docs/EFFECTS.md "$APP/Contents/Resources/EFFECTS.md"

# Icon
if [[ ! -f build/AppIcon.icns || scripts/make-icon.swift -nt build/AppIcon.icns ]]; then
  mkdir -p build/AppIcon.iconset
  swift scripts/make-icon.swift build/icon-1024.png >/dev/null
  for s in 16 32 128 256 512; do
    sips -z $s $s build/icon-1024.png --out build/AppIcon.iconset/icon_${s}x${s}.png >/dev/null
    sips -z $((s * 2)) $((s * 2)) build/icon-1024.png --out build/AppIcon.iconset/icon_${s}x${s}@2x.png >/dev/null
  done
  iconutil -c icns build/AppIcon.iconset -o build/AppIcon.icns
fi
cp build/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>${BUNDLE_ID}</string>
  <key>CFBundleName</key><string>Folio</string>
  <key>CFBundleDisplayName</key><string>Folio</string>
  <key>CFBundleExecutable</key><string>Folio</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${BUILD}</string>
  <key>CFBundleDevelopmentRegion</key><string>en</string>
  <key>CFBundleLocalizations</key><array><string>en</string><string>zh-Hans</string></array>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>LSUIElement</key><true/>
  <key>LSApplicationCategoryType</key><string>public.app-category.utilities</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict>
</plist>
PLIST

IDENTITY="${SIGN_IDENTITY:-}"
if [[ -z "$IDENTITY" ]]; then
  IDENTITY=$(security find-identity -v -p codesigning | grep -m1 "Developer ID Application" | sed -E 's/.*"(.*)"/\1/' || true)
fi
if [[ -z "$IDENTITY" ]]; then
  IDENTITY=$(security find-identity -v -p codesigning | grep -m1 "Apple Development" | sed -E 's/.*"(.*)"/\1/' || true)
fi
if [[ -z "$IDENTITY" ]]; then
  # Use stable local self-signed identity if present so macOS TCC permissions persist across rebuilds/updates.
  IDENTITY=$(security find-identity -p codesigning "$HOME/Library/Keychains/login.keychain-db" 2>/dev/null \
    | grep -m1 '"Folio Local Signing"' | awk '{print $2}' || true)
fi
[[ -z "$IDENTITY" ]] && IDENTITY="-"

TS="--timestamp=none"
if [[ "${RELEASE:-0}" == 1 && "$IDENTITY" != "-" && ! "$IDENTITY" =~ ^[0-9A-Fa-f]{40}$ ]]; then
  TS="--timestamp"
fi
if [[ "$IDENTITY" == "-" ]]; then
  codesign --force --options runtime $TS --sign - "$APP"
elif [[ "$IDENTITY" =~ ^[0-9A-Fa-f]{40}$ ]]; then
  # Embed a stable Designated Requirement tied to Bundle ID + leaf cert hash (not CDHash) so TCC permissions survive updates.
  REQ="=designated => identifier \"${BUNDLE_ID}\" and certificate leaf = H\"${IDENTITY}\""
  codesign --force --options runtime $TS --requirements "$REQ" --sign "$IDENTITY" "$APP"
else
  codesign --force --options runtime $TS --sign "$IDENTITY" "$APP"
fi
echo "built $APP (signed: $IDENTITY)"
