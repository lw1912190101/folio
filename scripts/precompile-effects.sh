#!/bin/bash
# Each built-in gets its own library so custom shaders and existing entry points stay unchanged.
# On a machine with only Command Line Tools, Folio can still compile the bundled .metal sources.
set -euo pipefail
effects="${1:?Pass the bundled Effects directory}"
if ! xcrun --sdk macosx --find metal >/dev/null 2>&1 || ! xcrun --sdk macosx --find metallib >/dev/null 2>&1; then
  echo "Metal compiler unavailable, keeping runtime shader compilation."
  exit 0
fi

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
mkdir -p "$effects/Compiled"
for source in "$effects"/*.metal; do
  name=$(basename "$source")
  [[ "$name" == prelude.metal ]] && continue
  # Keep the concatenated bytes identical to EffectLibrary.compile.
  { cat "$effects/prelude.metal"; printf '\n#line 1 "%s"\n' "$name"; cat "$source"; } > "$tmp/full.metal"
  key=$(shasum -a 256 "$tmp/full.metal" | awk '{print $1}')
  xcrun --sdk macosx metal -mmacosx-version-min=14.0 -c "$tmp/full.metal" -o "$tmp/effect.air"
  xcrun --sdk macosx metallib "$tmp/effect.air" -o "$tmp/effect.metallib"
  mv "$tmp/effect.metallib" "$effects/Compiled/$key.metallib"
done
