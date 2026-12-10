#!/bin/bash
set -euo pipefail

source_dir="$(cd "$(dirname "$0")" && pwd)"
app="${1:-$source_dir/Monitor de Tokens.app}"
stage="$(mktemp -d "${TMPDIR:-/tmp}/monitor-tokens-build.XXXXXX")"
install_stage=
lock=
installed=0

cleanup() {
    if [ -n "$install_stage" ]; then
        local previous="$install_stage/previous.app"
        if [ "$installed" -eq 0 ] && [ -e "$previous" ]; then
            if [ ! -e "$app" ] && [ ! -L "$app" ]; then
                mv "$previous" "$app" || true
            fi
        fi
        if [ "$installed" -eq 0 ] && [ -e "$previous" ]; then
            echo "The previous app was preserved at: $previous" >&2
        else
            rm -rf "$install_stage"
        fi
    fi
    if [ -n "$lock" ]; then rmdir "$lock"; fi
    rm -rf "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

bundle="$stage/Monitor de Tokens.app"
executable="$bundle/Contents/MacOS/MonitorDeTokens"
identity="${SIGNING_IDENTITY:--}"
architectures="${ARCHS:-$(uname -m)}"
sdk="$(xcrun --sdk "${SDKROOT:-macosx}" --show-sdk-path)"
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
    xcrun swiftc -sdk "$sdk" -O -target "$architecture-apple-macosx14.0" \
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
mkdir -p "$(dirname "$app")"
app_parent="$(cd "$(dirname "$app")" && pwd)"
app="$app_parent/$(basename "$app")"
lock_path="$app_parent/.$(basename "$app").install-lock"
if ! mkdir "$lock_path"; then
    echo "Could not lock the installation path: $app" >&2
    exit 1
fi
lock="$lock_path"
if [ -L "$app" ]; then
    echo "The installation path is a symbolic link: $app" >&2
    exit 1
fi
if [ -e "$app" ]; then
    identifier="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist" 2>/dev/null || true)"
    if [ "$identifier" != "br.com.local.monitor-tokens" ]; then
        echo "The installation path is occupied by a different app: $app" >&2
        exit 1
    fi
fi

# Copy into a new directory on the destination volume. Merging into an existing
# bundle would retain its Finder metadata or stale resource files.
install_stage="$(mktemp -d "$app_parent/.monitor-tokens-install.XXXXXX")"
candidate="$install_stage/new.app"
cp -RX "$bundle" "$candidate"
/usr/bin/codesign --verify --deep --strict "$candidate"
if [ -e "$app" ]; then mv "$app" "$install_stage/previous.app"; fi
mv "$candidate" "$app"
if ! /usr/bin/codesign --verify --deep --strict "$app"; then
    mv "$app" "$candidate"
    exit 1
fi
installed=1
