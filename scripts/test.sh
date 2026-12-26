#!/bin/bash
# Local and CI checks run from source. They never install, sign, or launch the menu bar app.
set -euo pipefail
cd "$(dirname "$0")/.."
args=()
# Isolation keeps the strict input/capture deadlines independent of the
# concurrent shader compilation and stress scenarios in other suites.
test_args=(--disable-xctest --no-parallel)
dev=$(xcode-select -p)
if [[ "$dev" == /Library/Developer/CommandLineTools ]]; then
  if [[ -z "${SDKROOT:-}" && ! -f "$dev/usr/lib/swift/host/plugins/libSwiftUIMacros.dylib" ]]; then
    sdk=$(ls -d "$dev"/SDKs/MacOSX26*.sdk 2>/dev/null | sort -V | tail -1 || true)
    if [[ -n "$sdk" ]]; then
      export SDKROOT="$sdk"
      args+=(--build-system native)
    fi
  fi
  fw="$dev/Library/Developer/Frameworks"
  if [[ -d "$fw/Testing.framework" ]]; then
    test_args+=(-Xswiftc "-F$fw" -Xlinker -rpath -Xlinker "$fw")
  fi
fi

# Bash 3.2 treats an empty array as unset under nounset.
swift test ${args[@]+"${args[@]}"} "${test_args[@]}"
swift build -c release ${args[@]+"${args[@]}"}
bin=$(swift build -c release ${args[@]+"${args[@]}"} --show-bin-path)
gpu=$(swift -e 'import Metal; print(MTLCreateSystemDefaultDevice() == nil ? "no" : "yes")')
if [[ "$gpu" == "no" ]]; then
  echo "No Metal device. Skipping on-device shader checks."
  exit 0
fi
empty=$(mktemp -d)
trap 'rm -rf "$empty"' EXIT
for check in --check --validate --bench; do
  "$bin/Folio" "$check" --effects-dir "$empty"
done
