# 从源码构建 Mac 工具集

[返回首页](../README.md) · [文件处理依赖](file-processing.md) · [版本记录](../CHANGELOG.md)

使用 Apple 芯片 Mac 和包含 macOS 26 或更新 SDK 的 Xcode。在仓库根目录运行以下命令。

```sh
./build.sh --stage
bash work/qa/run-shelf.sh --check
bash work/qa/run-hover.sh --check Sources
```

第一条命令编译 arm64 应用、校验代码签名并运行七个模块的离线自测。最后一行输出应用路径，不影响正在使用的版本。首次构建需要联网获取并校验 [Sparkle 2.11.0](https://github.com/sparkle-project/Sparkle/releases/tag/2.11.0)，许可文本随应用分发。

后两条命令只检查测试程序能否编译。实际交互测试需要内建刘海屏和外接屏，把 `--check` 换成 `--run`。测试使用临时文件、独立拖放板和模拟指针。

## 本机安装和签名

取出暂存文件、保存贴图并退出旧版，再运行 `./build.sh` 安装到 `~/Applications`。若运行的是其他目录中的副本，先确认要保留的安装位置。

- 配置 `APPLE_DEVELOPMENT` 可用本机的 Apple Development 身份开发。无参数安装也会尝试读取本地 `work/apple-development.sha1`。该文件不进入 Git，分发构建不会自动读取它。
- 未设置证书时使用临时签名。更新后系统可能需要重新授权。已使用证书签名的安装不能直接由无证书构建覆盖。
- Developer ID 构建可设置 `DEVELOPER_ID_APPLICATION`。签名、Apple 公证和 Sparkle 更新签名各自独立，打包脚本不提交公证。

## 维护者发布流程

1. 递增 `Resources/Info.plist` 中的显示版本与整数构建号，更新 README 下载地址和 CHANGELOG。确认公开构建不使用个人开发身份。
2. 运行 `./build.sh --stage`。在持有项目更新密钥的 Mac 上，用 Python 3.9 或更高版本运行下方命令。默认要求 Developer ID 和 Hardened Runtime。项目当前临时签名渠道需要显式追加 `--allow-adhoc`。
3. 核对 `work/release/<版本号>/` 下的 ZIP、appcast.xml 和 SHA256SUMS.txt。打包脚本会重新解压 ZIP，验证包内文件、公钥、更新签名和校验和。
4. 推送对应源码和版本标签，三个附件放入同一 GitHub Release。下载复查后再设置为最新版。不要手动编辑签名后的 XML。

```sh
python3 scripts/package-release.py "/path/to/Mac 工具集.app" --notes-file changes.txt
```

独立发行的分支需要自己的应用标识、更新地址、公钥及发布配置。请勿提交私钥、个人签名身份或本机凭证。
