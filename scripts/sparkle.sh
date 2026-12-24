#!/bin/bash
# Embed the pinned Sparkle release, or print the verified command-line tools path.
set -euo pipefail
[[ $# == 1 && ( "$1" == --tools || ( -f "$1/Info.plist" && -d "$1/Resources" ) ) ]] || {
    echo "Usage: $0 <build-product.app/Contents> | --tools" >&2
    exit 64
}
contents=$1
root="$(cd "$(dirname "$0")/.." && pwd -P)"
version=2.11.0
digest=34940e60a4f8a0b1c3bcbb8a6ecc15a0708b55d0b667e9a3bfc732df354bb89e
name="Sparkle-$version.tar.xz"
cache="$root/work/deps"
archive="$cache/$name"
mkdir -p "$cache"
tmp="$(mktemp -d "$cache/.sparkle.XXXXXXXX")"
trap 'rm -rf -- "$tmp"' EXIT

# Cache only the verified archive. A previous extraction may have been re-signed.
if [[ -e "$archive" ]]; then
    [[ ! -L "$archive" && -f "$archive" ]] || { echo "缓存文件异常：$archive" >&2; exit 1; }
    cp "$archive" "$tmp/$name"
else
    curl -q --fail --silent --show-error --location --retry 3 --connect-timeout 20 --max-time 180 \
        --proto '=https' --proto-redir '=https' --output "$tmp/$name" \
        "https://github.com/sparkle-project/Sparkle/releases/download/$version/$name"
fi
if ! (cd "$tmp" && printf '%s  %s\n' "$digest" "$name" | shasum -a 256 --check --status); then
    echo "Sparkle $version SHA-256 校验失败，请检查 $archive" >&2
    exit 1
fi
# Publish complete files atomically, even on concurrent clean builds.
cache_verified_file() {
    if [[ ! -e "$2" ]]; then
        ln "$1" "$2" 2>/dev/null || [[ -f "$2" ]]
    fi
    [[ ! -L "$2" && -f "$2" ]]
    cmp "$1" "$2" >&2
}
cache_verified_file "$tmp/$name" "$archive"
if [[ "$contents" == --tools ]]; then
    # Release tools live outside application bundles. Validate cached binaries
    # against the verified archive on every invocation, including offline use.
    tools="$cache/Sparkle-$version-tools"
    mkdir -p "$tools/bin"
    tar -xf "$tmp/$name" -C "$tmp" ./bin ./LICENSE
    for file in LICENSE bin/BinaryDelta bin/generate_appcast bin/generate_keys bin/sign_update; do
        cache_verified_file "$tmp/$file" "$tools/$file"
        if [[ "$file" != LICENSE ]]; then
            [[ -x "$tools/$file" ]]
            codesign --verify --strict "$tools/$file"
        fi
    done
    printf '%s\n' "$tools/bin"
    exit 0
fi
tar -xf "$tmp/$name" -C "$tmp" ./Sparkle.framework ./LICENSE
framework="$tmp/Sparkle.framework"
[[ "$(plutil -extract CFBundleShortVersionString raw "$framework/Resources/Info.plist")" == "$version" ]]
codesign --verify --deep --strict "$framework"

# Local builds keep all upstream signatures. For distribution, sign the staged
# copy inside out per https://sparkle-project.org/documentation/sandboxing/.
if [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]]; then
    signing=(--force --sign "$DEVELOPER_ID_APPLICATION" --options runtime --timestamp)
    inner="$framework/Versions/B"
    codesign "${signing[@]}" "$inner/XPCServices/Installer.xpc"
    codesign "${signing[@]}" --preserve-metadata=entitlements "$inner/XPCServices/Downloader.xpc"
    codesign "${signing[@]}" "$inner/Autoupdate"
    codesign "${signing[@]}" "$inner/Updater.app"
    codesign "${signing[@]}" "$framework"
    codesign --verify --deep --strict "$framework"
fi

mkdir -p "$contents/Frameworks"
target="$contents/Frameworks/Sparkle.framework"
if [[ -e "$target" || -L "$target" ]]; then mv "$target" "$tmp/previous.framework"; fi
mv "$framework" "$target"
mv "$tmp/LICENSE" "$contents/Resources/Sparkle-LICENSE.txt"
