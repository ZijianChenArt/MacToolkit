#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
case "${1:-}" in
  ""|--stage|--self-test) ;;
  *) echo "Usage: ./build.sh [--stage|--self-test]" >&2; exit 64 ;;
esac
mkdir -p work
stage=$(mktemp -d "$PWD/work/build.XXXXXXXX")
name="Mac 工具集.app"
bundle="$stage/$name"
assets="$bundle/Contents/Resources"
mkdir -p "$bundle/Contents/MacOS" "$assets"
cp Resources/Info.plist "$bundle/Contents/"
cp -R Sources "$stage/Sources"
cp -R Resources/AppIcon.icon "$stage/AppIcon.icon"
cp "$stage/AppIcon.icon/Assets/Case.svg" "$assets/"
xcrun actool --compile "$assets" --platform macosx --minimum-deployment-target 26.0 \
   --app-icon AppIcon --output-partial-info-plist "$stage/IconInfo.plist" --target-device mac "$stage/AppIcon.icon" >"$stage/assets.log" || { cat "$stage/assets.log"; exit 1; }
[[ -s "$assets/Assets.car" && -s "$assets/AppIcon.icns" ]]
plutil -lint "$bundle/Contents/Info.plist"
bash scripts/sparkle.sh "$bundle/Contents"
swiftc -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library -O -whole-module-optimization \
  -F "$bundle/Contents/Frameworks" -framework Sparkle -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' \
  -module-name MacToolkit "$stage"/Sources/*.swift -o "$bundle/Contents/MacOS/MacToolkit"
if [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]]; then
  codesign --force --sign "$DEVELOPER_ID_APPLICATION" --identifier local.chen.mactoolkit --options runtime --timestamp "$bundle"
  codesign --display --verbose=2 "$bundle" 2>&1 | grep -F 'Authority=Developer ID Application:'
else
  codesign --force --sign - --identifier local.chen.mactoolkit --timestamp=none "$bundle"
fi
codesign --verify --deep --strict --verbose=1 "$bundle"
"$bundle/Contents/MacOS/MacToolkit" --self-test
if [[ "${1:-}" == "--stage" || "${1:-}" == "--self-test" ]]; then echo "$bundle"; exit 0; fi
if pgrep -x MacToolkit >/dev/null; then
  echo "请先退出 Mac 工具集。新版本保留在 $bundle"
  exit 1
fi
if [[ -e "$name" ]]; then
  [[ "$(plutil -extract CFBundleIdentifier raw "$name/Contents/Info.plist")" == local.chen.mactoolkit ]] || { echo "文件名冲突，保留在 $bundle"; exit 1; }
  ditto -c -k --keepParent "$name" "$stage/previous.zip"
  mv "$name" "$stage/previous.app"
fi
if ! mv "$bundle" .; then
  if [[ -e "$stage/previous.app" ]]; then mv "$stage/previous.app" "$name"; fi
  exit 1
fi
if [[ -e "$stage/previous.app" ]]; then trash "$stage/previous.app"; fi
echo "已生成 $PWD/$name"
