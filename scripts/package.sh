#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
output="${1:-$root/dist}"
stage="$(mktemp -d "${TMPDIR:-/tmp}/monitor-tokens-package.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$root/Info.plist")"
bundle="$stage/Monitor de Tokens.app"
archive="Monitor-de-Tokens-$version-macOS-universal.zip"

if [ -n "${NOTARY_PROFILE:-}" ] && [ "${SIGNING_IDENTITY:--}" = "-" ]; then
    echo "SIGNING_IDENTITY must be a Developer ID Application identity to submit for notarization." >&2
    exit 1
fi
if [ -z "${NOTARY_PROFILE:-}" ]; then
    archive="Monitor-de-Tokens-$version-macOS-universal-teste.zip"
fi

ARCHS=arm64,x86_64 "$root/build.sh" "$bundle"
xcrun lipo "$bundle/Contents/MacOS/MonitorDeTokens" -verify_arch arm64 x86_64

pack() {
    /usr/bin/ditto -c -k --keepParent --norsrc "$bundle" "$stage/$archive"
}

pack
if [ -n "${NOTARY_PROFILE:-}" ]; then
    xcrun notarytool submit "$stage/$archive" --keychain-profile "$NOTARY_PROFILE" --wait
    xcrun stapler staple "$bundle"
    xcrun stapler validate "$bundle"
    rm "$stage/$archive"
    pack
fi

mkdir -p "$output"
(
    cd "$stage"
    /usr/bin/shasum -a 256 "$archive" > "$archive.sha256"
)
mv "$stage/$archive" "$stage/$archive.sha256" "$output/"
