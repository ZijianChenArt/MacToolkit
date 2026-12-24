#!/bin/bash
# Link the combined shelf test unit against the same modules as the app.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd -P)
src=$1
unit=$2
# Evaluate the virtual pointer on the main actor, including in Swift default arguments.
sed -i '' 's/NSPoint = ShelfTestInput.mouseLocation)/NSPoint = MainActor.assumeIsolated { ShelfTestInput.mouseLocation })/' "$unit"
out=$3
scratch=$(dirname "$out")
mkdir -p "$scratch/Contents/Resources"
cp "$here/../../Resources/Info.plist" "$scratch/Contents/Info.plist"
bash "$here/../../scripts/sparkle.sh" "$scratch/Contents"
fw="$scratch/Contents/Frameworks"
sed '/^@main$/d' "$src/Islet.swift" > "$scratch/Islet.swift"
files=()
while IFS= read -r -d '' file; do
    case "$file" in "$src"/Shelf*.swift|"$src/Islet.swift") continue ;; esac
    files+=("$file")
done < <(find "$src" -type f -name '*.swift' -print0)
swiftc -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library -whole-module-optimization \
  -F "$fw" -framework Sparkle -Xlinker -rpath -Xlinker "$fw" \
  "$unit" "$scratch/Islet.swift" "${files[@]}" -o "$out"
