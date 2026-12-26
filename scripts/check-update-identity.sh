#!/bin/bash
# Read-only preflight. Never stop the installed app before this succeeds.
set -euo pipefail
refuse() { echo "Folio update refused: $1" >&2; exit 1; }
[[ $# == 1 || $# == 2 ]] || refuse "pass the release app or the installed and candidate apps"
pin=$(cat "$(dirname "$0")/../SIGNING_CERT.sha1")
[[ "$pin" =~ ^[0-9A-F]{40}$ ]] || refuse "missing or malformed signing certificate fingerprint"
required="identifier \"app.folio.mac\" and certificate leaf = H\"$pin\""
designated_requirement() {
  codesign --display -r- "$@" 2>/dev/null | sed -nE 's/^(# )?designated => (.+)$/\2/p'
}

for app in "$@"; do
  plist="$app/Contents/Info.plist"
  [[ -d "$app" && ! -L "$app" &&
     "$(plutil -extract CFBundleIdentifier raw "$plist")" == app.folio.mac &&
     "$(plutil -extract CFBundleExecutable raw "$plist")" == Folio ]] || refuse "not a Folio bundle: $app"
  codesign --verify --strict --deep --all-architectures -R "=$required" "$app"
done

old=$(designated_requirement "$1")
new=$(designated_requirement "${2:-$1}")
[[ -n "$old" && "$old" == "$new" ]] || refuse "signing requirements differ. macOS may request permissions again."

# A matching requirement string alone does not prove that a binary satisfies it.
# Check every slice and require the same leaf certificate, including across architectures.
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
identity=""
index=0
for app in "$@"; do
  codesign --verify --strict --all-architectures -R="identifier \"app.folio.mac\" and ($old)" "$app"
  archs=$(lipo -archs "$app/Contents/MacOS/Folio")
  [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]] || refuse "expected a universal Folio release"
  for arch in $archs; do
    index=$((index + 1))
    prefix="$tmp/cert-$index-"
    req=$(designated_requirement --architecture "$arch" --extract-certificates="$prefix" "$app")
    [[ -s "${prefix}0" ]] || refuse "missing signing certificate for $arch"
    [[ "$req" == "$old" ]] || refuse "different signing requirement for $arch"
    leaf=$(shasum -a 256 "${prefix}0" | awk '{print $1}')
    [[ -n "$leaf" && ( -z "$identity" || "$leaf" == "$identity" ) ]] || refuse "signing certificate changed for $arch"
    identity="$leaf"
  done
done
