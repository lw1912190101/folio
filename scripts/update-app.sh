#!/bin/bash
# Builds Folio.app with the stable local signing identity and updates /Applications/Folio.app in place
# so macOS Accessibility & Screen Recording permissions are preserved across updates.
set -euo pipefail
cd "$(dirname "$0")/.."

scripts/build-app.sh

TARGET="/Applications/Folio.app"
osascript -e 'tell application "Folio" to quit' 2>/dev/null || true
pkill -f '/Applications/Folio\.app/Contents/MacOS/Folio' 2>/dev/null || true
sleep 0.4

if [[ -d "$TARGET" ]]; then
  rsync -a --delete build/Folio.app/ "$TARGET/"
else
  ditto build/Folio.app "$TARGET"
fi

codesign --verify --deep --strict "$TARGET"
open "$TARGET"
echo "updated and launched $TARGET"
