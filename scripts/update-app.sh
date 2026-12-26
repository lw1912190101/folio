#!/bin/bash
# Updates an existing Folio. A first installation or signing migration is a separate operation.
set -euo pipefail
[[ $# -le 1 ]] || { echo "Usage: $0 [Folio.app or release.zip]" >&2; exit 64; }
candidate="${1:-}"
if [[ $# == 1 ]]; then
  [[ -n "$candidate" ]] || exit 64
  [[ "$candidate" == /* ]] || candidate="$PWD/$candidate"
fi
cd "$(dirname "$0")/.."
target=/Applications/Folio.app
[[ -d "$target" && ! -L "$target" ]] || { echo "Expected an existing $target." >&2; exit 1; }
if [[ -z "$candidate" ]]; then
  [[ "${BUNDLE_ID:-app.folio.mac}" == app.folio.mac ]] || { echo "Expected app.folio.mac." >&2; exit 1; }
  UNIVERSAL=1 scripts/build-app.sh
  candidate=build/Folio.app
fi
[[ ! "$candidate" -ef "$target" ]] || { echo "Choose a separate signed candidate." >&2; exit 1; }
# Compile the same verifier and rollback code shipped inside Folio. This bridge also
# works from 1.2.1, before the app had its own update UI. Future clients need only a ZIP.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc Sources/Folio/Core/Core.swift Sources/Folio/Core/Relaunch.swift \
  Sources/Folio/Updates/*.swift scripts/install-verified.swift -o "$tmp/folio-install"
"$tmp/folio-install" "$candidate"
