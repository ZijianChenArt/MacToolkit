#!/bin/bash
# No GUI by default. Run --run on a Mac with both a notched display and a normal display.
set -euo pipefail
case "${1:---check}" in
    --check|--run) ;;
    *) echo 'Usage: run-shelf.sh [--check|--run]' >&2; exit 64 ;;
esac

here="$(cd "$(dirname "$0")" && pwd -P)"
root="${MAC_TOOLKIT_ROOT:-$(cd "$here/../.." && pwd -P)}"
workdir="$(mktemp -d "${TMPDIR:-/tmp}/mac-shelf-qa.XXXXXXXX")"
trap 'rm -rf -- "$workdir"' EXIT
cd "$root"
test -f Sources/ShelfController.swift && test -f Sources/ShelfCanvas.swift || {
    echo 'Set MAC_TOOLKIT_ROOT to the directory containing Sources.' >&2; exit 66
}

# Compile the current shelf files in one temporary unit. This gives the test extensions
# access to private state without adding test hooks to the app. Only the input source
# (pointer/button queries and monitor registration) is swapped for a local test double.
{
    cat "$here/VirtualInput.swift"
    for file in Sources/Shelf*.swift; do
        printf '\n'
        sed -E 's/NSEvent\.(mouseLocation|pressedMouseButtons|addGlobalMonitorForEvents|addLocalMonitorForEvents|removeMonitor)/ShelfTestInput.\1/g' "$file"
    done
    printf '\n'
    cat "$here/ShelfTests.swift"
} > "$workdir/ShelfHarness.swift"

printf 'Shelf source snapshot\n'
shasum -a 256 Sources/Shelf*.swift
swiftc -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library \
  "$workdir/ShelfHarness.swift" -o "$workdir/ShelfHarness"
if [ "${1:---check}" = --run ]; then
    mkdir "$workdir/fixtures"
    "$workdir/ShelfHarness" "$workdir/fixtures"
else
    printf 'Compile succeeded. No windows opened. Pass --run for the two-display test.\n'
fi
