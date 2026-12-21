#!/bin/bash
# Default to compilation only. Source directory is relative to the invocation directory.
set -euo pipefail
mode=${1:---check}
case "$mode" in
    --run|--check) ;;
    *) echo "Usage: $0 [--check|--run] [Sources|work/baseline]" >&2; exit 64 ;;
esac
here=$(cd "$(dirname "$0")" && pwd -P)
sourceDir=${2:-"$here/../../Sources"}
test -f "$sourceDir/ShelfController.swift" && test -f "$sourceDir/ShelfCanvas.swift" || {
    echo "Missing shelf sources in $sourceDir" >&2; exit 66
}
scratch=$(mktemp -d "${TMPDIR:-/tmp}/shelf-hover-qa.XXXXXXXX")
trap 'rm -rf -- "$scratch"' EXIT
{
    cat "$here/VirtualInput.swift"
    for file in "$sourceDir"/Shelf*.swift; do
        printf '\n'
        sed -E 's/NSEvent\.(mouseLocation|pressedMouseButtons|addGlobalMonitorForEvents|addLocalMonitorForEvents|removeMonitor)/ShelfTestInput.\1/g' "$file"
    done
    printf '\n'
    cat "$here/HoverBench.swift"
} > "$scratch/Bench.swift"
printf 'Hover QA %s [%s]\n' "$sourceDir" "$(shasum -a 256 "$scratch/Bench.swift" | cut -c1-12)"
swiftc -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library "$scratch/Bench.swift" -o "$scratch/Bench"
if [ "$mode" = --run ]; then
    mkdir "$scratch/files"
    "$scratch/Bench" "$scratch/files"
else
    echo 'Compile succeeded. No windows opened.'
fi
