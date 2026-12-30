#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"
case "${1:-}" in
  ""|--stage|--self-test) ;;
  *) echo "Usage: ./build.sh [--stage|--self-test]" >&2; exit 64 ;;
esac
# Local installs reuse the selected signing identity. Staging for public
# releases must never automatically embed the personal certificate.
if [[ -z "${1:-}" && -z "${DEVELOPER_ID_APPLICATION:-}${APPLE_DEVELOPMENT:-}" && -f work/apple-development.sha1 ]]; then
  APPLE_DEVELOPMENT=$(<work/apple-development.sha1)
  if [[ ${#APPLE_DEVELOPMENT} != 40 || "$APPLE_DEVELOPMENT" == *[^0-9A-Fa-f]* ]] ||
     ! security find-identity -v -p codesigning | grep -F "$APPLE_DEVELOPMENT" | grep -F '"Apple Development:' >/dev/null; then
    echo "本机开发证书不可用，请在 Xcode 中检查证书并更新 work/apple-development.sha1。" >&2
    exit 1
  fi
fi
mkdir -p work
stage=$(mktemp -d "$PWD/work/build.XXXXXXXX")
name="Mac 工具集.app"
bundle="$stage/$name"
assets="$bundle/Contents/Resources"
mkdir -p "$bundle/Contents/MacOS" "$assets"
cp Resources/Info.plist "$bundle/Contents/"
cp Resources/Duo-LICENSE.txt "$assets/"
cp -R Sources "$stage/Sources"
cp -R Resources/AppIcon.icon "$stage/AppIcon.icon"
cp "$stage/AppIcon.icon/Assets/Case.svg" "$assets/"
xcrun actool --compile "$assets" --platform macosx --minimum-deployment-target 26.0 \
   --app-icon AppIcon --output-partial-info-plist "$stage/IconInfo.plist" --target-device mac "$stage/AppIcon.icon" >"$stage/assets.log" || { cat "$stage/assets.log"; exit 1; }
[[ -s "$assets/Assets.car" && -s "$assets/AppIcon.icns" ]]
plutil -lint "$bundle/Contents/Info.plist"
bash scripts/sparkle.sh "$bundle/Contents"
swift_files=("$stage"/Sources/**/*.swift(N))
swiftc -swift-version 5 -target arm64-apple-macos26.0 -parse-as-library -O -whole-module-optimization \
  -F "$bundle/Contents/Frameworks" -framework Sparkle -Xlinker -rpath -Xlinker '@executable_path/../Frameworks' \
  -module-name MacToolkit "${swift_files[@]}" -o "$bundle/Contents/MacOS/MacToolkit"
if [[ -n "${DEVELOPER_ID_APPLICATION:-}" ]]; then
  codesign --force --sign "$DEVELOPER_ID_APPLICATION" --identifier local.chen.mactoolkit --options runtime --timestamp "$bundle"
  codesign --display --verbose=2 "$bundle" 2>&1 | grep -F 'Authority=Developer ID Application:'
elif [[ -n "${APPLE_DEVELOPMENT:-}" ]]; then
  codesign --force --sign "$APPLE_DEVELOPMENT" --identifier local.chen.mactoolkit --timestamp=none "$bundle"
  codesign --display --verbose=2 "$bundle" 2>&1 | grep -F 'Authority=Apple Development:'
else
  echo "使用临时签名，更新后 macOS 可能要求重新授权。" >&2
  codesign --force --sign - --identifier local.chen.mactoolkit --timestamp=none "$bundle"
fi
codesign --verify --deep --strict --verbose=1 "$bundle"
"$bundle/Contents/MacOS/MacToolkit" --self-test
if [[ "${1:-}" == "--stage" || "${1:-}" == "--self-test" ]]; then echo "$bundle"; exit 0; fi
if pgrep -x MacToolkit >/dev/null; then
  echo "请先退出 Mac 工具集。新版本保留在 $bundle"
  exit 1
fi
mkdir -p "$HOME/Applications"
dest="$HOME/Applications/$name"
if [[ -L "$dest" ]]; then echo "安装位置为符号链接，保留在 $bundle"; exit 1; fi
if [[ -e "$dest" ]]; then
  [[ "$(plutil -extract CFBundleIdentifier raw "$dest/Contents/Info.plist")" == local.chen.mactoolkit ]] || { echo "文件名冲突，保留在 $bundle"; exit 1; }
  if codesign --display --verbose=2 "$dest" 2>&1 | grep -q '^Authority=' && [[ -z "${DEVELOPER_ID_APPLICATION:-}${APPLE_DEVELOPMENT:-}" ]]; then
    echo "已安装版使用证书签名，请指定原签名身份。新版本保留在 $bundle"
    exit 1
  fi
  ditto -c -k --keepParent "$dest" "$stage/previous.zip"
  mv "$dest" "$stage/previous.backup"
fi
if ! mv "$bundle" "$dest"; then
  if [[ -e "$stage/previous.backup" ]]; then mv "$stage/previous.backup" "$dest"; fi
  exit 1
fi
if [[ -e "$stage/previous.backup" ]]; then trash "$stage/previous.backup"; fi
echo "已安装 $dest"
