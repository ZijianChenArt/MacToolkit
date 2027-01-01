#!/bin/bash
# No GUI by default. Run --run on a Mac with both a notched display and a normal display.
set -euo pipefail
case "${1:---check}" in
    --check|--shared-tray|--touch-drop|--run|--clipboard|--processing|--groups|--groups-low|--markup) ;;
    *) echo 'Usage: run-shelf.sh [--check|--shared-tray|--touch-drop|--run|--clipboard|--processing|--groups|--groups-low|--markup]' >&2; exit 64 ;;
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
        sed -E 's/let dragBoard = NSPasteboard\(name: \.drag\)/let dragBoard = NSPasteboard.withUniqueName()/;s/NSEvent\.(mouseLocation|pressedMouseButtons|addGlobalMonitorForEvents|addLocalMonitorForEvents|removeMonitor)/ShelfTestInput.\1/g' "$file"
    done
    printf '\n'
    if [ "${1:---check}" != --clipboard ]; then cat "$here/ShelfTests.swift" "$here/GroupTests.swift" "$here/PinMarkupTests.swift"; fi
} > "$workdir/ShelfHarness.swift"

if [ "${1:---check}" = --markup ]; then
    # Exercise the real copy buttons and keyboard shortcut on a private pasteboard.
    cp -R Sources "$workdir/Sources"
    panel="$workdir/Sources/ScreenPin/ScreenPinPanel.swift"
    sed -i '' 's/to pb: NSPasteboard = .general/to pb: NSPasteboard = qaPinPasteboard/' "$panel"
    grep -Fq 'to pb: NSPasteboard = qaPinPasteboard' "$panel"
    ! grep -Fq '.general' "$panel" || exit 1
    bash "$here/compile-shelf.sh" "$workdir/Sources" "$workdir/ShelfHarness.swift" "$workdir/ShelfHarness"
    plutil -replace CFBundleIdentifier -string "local.chen.mactoolkit.qa.$(uuidgen)" "$workdir/Contents/Info.plist"
    for tier in high low; do
        mkdir "$workdir/$tier"
        output="${GROUP_QA_OUT:-$workdir}/$tier"
        mkdir -p "$output"
        GROUP_QA_OUT="$output" CFFIXED_USER_HOME="$workdir/$tier" "$workdir/ShelfHarness" "$workdir/$tier" --markup -shelf.effectQuality "$tier"
    done
    exit
fi

if [ "${1:---check}" = --clipboard ]; then
    # Put the queue stall in a test-only extension, never in the app.
    cp -R Sources "$workdir/Sources"
    cat "$here/ClipboardScrollTests.swift" >> "$workdir/Sources/Clipboard/ClipboardStore.swift"
    bash "$here/compile-shelf.sh" "$workdir/Sources" "$workdir/ShelfHarness.swift" "$workdir/ShelfHarness"
    # The harness changes the tier and reads it back. Keep it out of the installed app's domain.
    plutil -replace CFBundleIdentifier -string "local.chen.mactoolkit.qa.$(uuidgen)" "$workdir/Contents/Info.plist"
    mkdir -p "$workdir/fixtures"
    CFFIXED_USER_HOME="$workdir/fixtures" "$workdir/ShelfHarness" "$workdir/fixtures"
    exit
fi

printf 'Shelf source snapshot\n'
shasum -a 256 Sources/Shelf*.swift
bash "$here/compile-shelf.sh" Sources "$workdir/ShelfHarness.swift" "$workdir/ShelfHarness"
if [ "${1:---check}" = --shared-tray ]; then
    plutil -replace CFBundleIdentifier -string "local.chen.mactoolkit.qa.$(uuidgen)" "$workdir/Contents/Info.plist"
    mkdir "$workdir/fixtures"
    CFFIXED_USER_HOME="$workdir/fixtures" "$workdir/ShelfHarness" --shared-tray
elif [ "${1:---check}" = --touch-drop ]; then
    plutil -replace CFBundleIdentifier -string "local.chen.mactoolkit.qa.$(uuidgen)" "$workdir/Contents/Info.plist"
    mkdir "$workdir/fixtures"
    CFFIXED_USER_HOME="$workdir/fixtures" "$workdir/ShelfHarness" "$workdir/fixtures" --touch-drop
elif [ "${1:---check}" = --processing ] || [ "${1:-}" = --groups ] || [ "${1:-}" = --groups-low ]; then
    # The real codecs write to Library/Caches. Isolate their output from the running app.
    mkdir "$workdir/fixtures"
    # Always check the rendered glyphs on the fixture windows. Keep the PNGs
    # only when a separate output directory was explicitly supplied.
    tier=medium
    if [ "$1" = --groups-low ]; then
        # The material test switches the local glass preference in both directions.
        plutil -replace CFBundleIdentifier -string "local.chen.mactoolkit.qa.$(uuidgen)" "$workdir/Contents/Info.plist"
        tier=low
        set -- --groups
    fi
    if [ "$1" = --groups ]; then export GROUP_QA_OUT="${GROUP_QA_OUT:-$workdir}"; fi
    CFFIXED_USER_HOME="$workdir/fixtures" "$workdir/ShelfHarness" "$workdir/fixtures" "$1" -shelf.effectQuality "$tier"
elif [ "${1:---check}" = --run ]; then
    mkdir "$workdir/fixtures"
    "$workdir/ShelfHarness" "$workdir/fixtures" -shelf.idleDisplay aiQuota -shelf.showAIQuotaInNotch YES -shelf.effectQuality medium
else
    printf 'Compile succeeded. No windows opened. Pass --run for the two-display test.\n'
fi
