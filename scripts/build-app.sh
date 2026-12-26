#!/bin/bash
# The Folio release identity is pinned by public certificate fingerprint.
# For independent development, use a different Bundle ID (for example BUNDLE_ID=local.folio.dev).
# UNIVERSAL=1 builds for both Apple silicon and Intel.
set -euo pipefail
cd "$(dirname "$0")/.."

export VERSION="${VERSION:-$(cat VERSION)}"
BUNDLE_ID="${BUNDLE_ID:-app.folio.mac}"
[[ "$VERSION" =~ ^[0-9]+[.][0-9]+[.][0-9]+$ ]] || { echo "Expected a three-part Folio version." >&2; exit 1; }
BUILD="${BUILD:-$(awk -F. '{print $1*10000+$2*100+$3}' <<<"$VERSION")}"
[[ "$BUILD" =~ ^[0-9]+$ && "$BUNDLE_ID" =~ ^[a-zA-Z0-9.-]+$ ]] || exit 1
if [[ "$BUNDLE_ID" == app.folio.mac ]]; then
  IDENTITY=$(cat SIGNING_CERT.sha1)
  if [[ ! "$IDENTITY" =~ ^[0-9A-F]{40}$ || "${SIGN_IDENTITY:-$IDENTITY}" != "$IDENTITY" ]]; then
    echo "Refusing to change the signing identity of app.folio.mac." >&2
    exit 1
  fi
  # Self-signed leaf certificates do not appear with find-identity -v.
  if ! security find-identity -p codesigning | awk -v id="$IDENTITY" '$2 == id { found=1 } END { exit !found }'; then
    echo "Missing the original Folio signing identity. Restore it in Keychain Access on the signing Mac." >&2
    exit 1
  fi
else
  IDENTITY="${SIGN_IDENTITY:--}"
fi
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
(cd Effects && printf '%s\n' *.metal | sed -e 's/\.metal$//' -e '/^prelude$/d' | LC_ALL=C sort | diff -u BundledEffects.txt -)
cp Effects/BundledEffects.txt docs/ReleaseNotes.txt "$APP/Contents/Resources/"
cp Effects/*.metal Effects/LegacySHA256.txt "$APP/Contents/Resources/Effects/"
if ! scripts/precompile-effects.sh "$APP/Contents/Resources/Effects"; then
  echo "Warning: some shaders could not be precompiled. Missing libraries will compile at runtime." >&2
fi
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
  <key>NSScreenCaptureUsageDescription</key><string>Folio uses temporary in-memory window snapshots to animate closing windows.</string>
  <key>NSHumanReadableCopyright</key><string>MIT License</string>
</dict>
</plist>
PLIST

if [[ "$BUNDLE_ID" == app.folio.mac ]]; then
  req="identifier \"$BUNDLE_ID\" and certificate leaf = H\"$IDENTITY\""
  codesign --force --options runtime --timestamp=none --requirements "=designated => $req" --sign "$IDENTITY" "$APP"
  codesign --verify --strict --deep --all-architectures -R "=$req" "$APP"
else
  codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP"
  codesign --verify --strict --deep --all-architectures "$APP"
fi
echo "Built $APP (signed: $IDENTITY)"
