#!/bin/bash
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd -P)"
root="${MAC_TOOLKIT_ROOT:-$(cd "$here/../.." && pwd -P)}"
scratch="$(mktemp -d "${TMPDIR:-/tmp}/mac-scroll-qa.XXXXXXXX")"
trap 'rm -rf -- "$scratch"' EXIT
cat "$root/Sources/ScrollEngine.swift" "$here/ScrollWorkerTests.swift" > "$scratch/Tests.swift"
swiftc -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library -O "$scratch/Tests.swift" -o "$scratch/Tests"
"$scratch/Tests"
