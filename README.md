# Mac 工具集

一款运行在菜单栏的 macOS 小工具。把文件拖到屏幕上方暂存，在另一扇窗口或另一块屏幕取回。也可以分别设置鼠标和触控板的滚动方向，或把外设快捷键映射为常用按键。

[下载最新版本](https://github.com/ZijianChenArt/MacToolkit/releases/latest) · [1.3.1 安装包](https://github.com/ZijianChenArt/MacToolkit/releases/download/v1.3.1/MacToolkit-1.3.1.zip) · [更新记录](CHANGELOG.md)

![内屏刘海暂存区展开，示例背景和文件](docs/shelf.png)

## 安装

需要 Apple 芯片和 macOS 26 或更高版本。下载发行页中的 `MacToolkit-版本号.zip`，解压后将「Mac 工具集.app」移到「应用程序」文件夹，再打开。菜单栏的工具箱图标可进入设置。

1.3.1 使用本地签名，尚未经过 Apple Developer ID 签名和公证。macOS 可能阻止首次启动，请先核对来源及发行页的 SHA-256。可参阅 [Apple 对打开第三方应用的说明](https://support.apple.com/zh-cn/102445)。也可从本仓库自行构建。

## 使用

源码版 1.3.2 还支持从 Dock 的「下载」拖入文件。默认只用拖放附带的位图或同一暂存条目的已有预览，缺少预览时显示类型图标。要读取原件生成缩略图，请在「刘海暂存」中打开「图片和视频预览」和「读取 Dock 原件」。macOS 可能询问是否允许访问所在文件夹。

- **刘海暂存**　从访达拖入文件或文件夹，看到「松开即可暂存」后松手。外接屏的入口位于屏幕顶部中央。收起后移近数量标记即可展开，文件在玻璃外沿回弹时就能选择和拖动。按住 ⌘ 点选多项，或点「全选」跨页选择。
- **取回文件**　拖到目标窗口。目标接受拖放后，条目从暂存区移除。按 Esc 取消拖出会保留条目。文件在同一磁盘上通常会移动，按住 ⌥ 可以请求复制。暂存区只保存文件引用，移除或清空不会删除原文件。退出应用会清空列表。
- **滚动方向**　为鼠标和触控板分别设置方向。已启用 Mos 纵向反转时会暂停滚动接管。部分设备来源识别使用非公开接口，系统更新后可能需要重新验证。
- **按键映射**　在「添加规则」中录入触发键和发送键。单击模式在松开时发送一次，按住模式跟随按下和松开。录入窗口失去焦点时停止本次录入。

在「通用」检查实际运行状态。滚动和按键功能需要相应系统权限。显示「等待系统授权」时，按界面提示操作。首次运行会注册登录启动，可在「通用」中关闭。应用不会保存日常键入内容，玻璃效果不需要录屏权限。

## 更新

从 **1.3.0** 开始，「通用」提供「自动检查更新」和「检查更新…」。默认每天在后台检查一次，发现新版本会在工具箱菜单提醒，无需登录 GitHub。请在更新前取出暂存文件。此前的版本需要先手动安装一次 1.3.0 或更高版本。

更新由 [Sparkle](https://sparkle-project.org/) 提供，签名的[更新源](https://github.com/ZijianChenArt/MacToolkit/releases/latest/download/appcast.xml)与安装包一同发布。应用校验更新信息、应用标识和安装包签名。此签名与 macOS 的开发者签名和公证分开。更新检查会访问 GitHub，未开启 Sparkle 系统配置上报。

## 构建和测试

使用支持 macOS 26 或更高 SDK 的 Xcode。构建脚本会下载并校验固定版本的 Sparkle，编译 Apple 芯片版本并执行本地签名及三个模块的离线自测。`./build.sh` 默认安装到 `~/Applications`，避免从桌面运行和更新。使用 `--stage` 可仅生成到临时目录，保留已经安装的应用。

本机开发可将 `APPLE_DEVELOPMENT` 设为钥匙串中固定的 Apple Development 签名身份，正式发布使用 `DEVELOPER_ID_APPLICATION`。请保持签名身份与应用标识一致。两者均未设置时使用临时签名，新构建可能需要重新授权。

```sh
./build.sh --stage
bash work/qa/run-shelf.sh --check
bash work/qa/run-hover.sh --check Sources
```

在接有内置刘海屏和外接屏的 Mac 上，将 `--check` 改为 `--run` 可显示测试窗口，验证文件接收、悬停、回弹期间的交互和收起。测试使用临时文件与独立拖放板。

## 发布新版本

1. 递增 `Resources/Info.plist` 中的 `CFBundleShortVersionString` 和整数构建号 `CFBundleVersion`，更新版本记录。用 `./build.sh --stage` 构建，检查最后一行给出的应用路径。
2. 在持有此项目更新签名密钥的 Mac 上，使用 Python 3.9 或更高版本执行 `python3 scripts/package-release.py "/path/to/Mac 工具集.app" --notes-file changes.txt`。脚本会验证应用、公钥、更新签名及解压后的包，并写入 `work/release/版本号/`。
3. 推送对应源码与 `v版本号` 标签，将该目录的 ZIP、`appcast.xml`、`SHA256SUMS.txt` 一起上传至同一份 GitHub Release，再将其设为最新正式版本。不要手改签名后的 XML。更新私钥只存于发布者的钥匙串。

独立发行的分支需使用自己的应用标识、更新地址、签名密钥和发布配置。构建依赖 [Sparkle 2.11.0](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0)，许可文本随应用分发。
