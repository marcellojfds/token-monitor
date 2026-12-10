#!/bin/bash
set -euo pipefail

source_dir="$(cd "$(dirname "$0")" && pwd)"
app="${1:-$source_dir/Monitor de Tokens.app}"
stage="$(mktemp -d "${TMPDIR:-/tmp}/monitor-tokens-build.XXXXXX")"
trap 'rm -rf "$stage"' EXIT

bundle="$stage/Monitor de Tokens.app"
executable="$bundle/Contents/MacOS/MonitorDeTokens"
identity="${SIGNING_IDENTITY:--}"
architectures="${ARCHS:-$(uname -m)}"
mkdir -p "$bundle/Contents/MacOS"
cp -X "$source_dir/Info.plist" "$bundle/Contents/Info.plist"
cp -RX "$source_dir/Resources" "$bundle/Contents/Resources"

IFS=, read -r -a targets <<< "$architectures"
binaries=()
for architecture in "${targets[@]}"; do
    case "$architecture" in
        arm64|x86_64) ;;
        *) echo "Unsupported architecture: $architecture" >&2; exit 1 ;;
    esac
    binary="$stage/MonitorDeTokens-$architecture"
    xcrun swiftc -O -target "$architecture-apple-macosx14.0" \
        -module-cache-path "$stage/module-cache" \
        "$source_dir"/Sources/*.swift -o "$binary"
    binaries+=("$binary")
done

if [ "${#binaries[@]}" -eq 1 ]; then
    mv "${binaries[0]}" "$executable"
else
    xcrun lipo -create "${binaries[@]}" -output "$executable"
fi

if [ "$identity" = "-" ]; then
    /usr/bin/codesign --force --sign - "$bundle"
else
    /usr/bin/codesign --force --options runtime --timestamp --sign "$identity" "$bundle"
fi
/usr/bin/codesign --verify --strict "$bundle"

mkdir -p "$(dirname "$app")"
if [ -e "$app" ]; then
    # Preserve the existing path for repeated local builds.
    /usr/bin/ditto --noextattr --norsrc "$bundle" "$app"
else
    cp -RX "$bundle" "$app"
fi
/usr/bin/codesign --verify --strict "$app"
