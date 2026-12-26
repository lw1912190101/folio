#!/bin/bash
# Exercise a release pair in a disposable directory. Both paths must be absolute.
set -euo pipefail
[[ $# == 2 && "$1" == /* && "$2" == /* ]] || { echo "Usage: $0 /old/Folio.app /new/release.zip" >&2; exit 64; }
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
swiftc Sources/Folio/Core/Core.swift Sources/Folio/Updates/{ReleaseArchive,SignedRelease,UpdateHistory,UpdatePlan}.swift \
  scripts/test-release.swift -o "$tmp/folio-test-release"
"$tmp/folio-test-release" "$@"
