# 暂存盘文件处理

[返回首页](../README.md) · [版本记录](../CHANGELOG.md)

## 安装可选工具

基础 ZIP、7Z、TAR.GZ、TAR.XZ 打包及 JPG、PNG、HEIC、PDF 处理可直接使用。视频、音频处理需要 FFmpeg。导出 WebP 时建议单独安装 webp，部分 FFmpeg 构建未包含 libwebp。

本机增强工具通过 [Homebrew](https://brew.sh/zh-cn/) 安装，应用只检测和调用已有程序。工具没有打进应用包。可在另一台 Mac 上执行以下命令。

```sh
brew install ffmpeg sevenzip webp jpeg-turbo oxipng
```

系统自带工具和第三方工具可以共存。FFmpeg 优先使用用户在暂存盘设置中指定的路径。其他工具按顺序检查 `/opt/homebrew/bin` 和 `/usr/local/bin`。工具安装完成后重新启动应用。

## 选择处理方式

处理完成后，暂存盘会选中新生成的文件。可以直接继续转换或压缩，也可以点选原件或之前的结果。选中多项时，下一次操作只处理选中的文件。再次导出相同格式会生成新副本。

| 操作 | 实现和取舍 |
| --- | --- |
| ZIP、7Z | [7-Zip](https://github.com/ip7z/7zip) 的 Deflate 或 LZMA2，限制为 4 个线程，缺少 7-Zip 时使用系统 zip 或 tar |
| TAR.GZ、TAR.XZ | 系统 [bsdtar](https://github.com/libarchive/libarchive) 的 gzip 8 级或 xz 6 级，xz 使用两个线程 |
| JPG、PNG | ImageIO 编码，再由 [jpegtran](https://github.com/libjpeg-turbo/libjpeg-turbo) 或 [OxiPNG](https://github.com/oxipng/oxipng) 无损优化。只保留更小的结果。JPG 首次编码仍有损 |
| WebP | 优先系统可用的编码器，否则使用 [cwebp](https://github.com/webmproject/libwebp) 或支持 libwebp 的 FFmpeg。PNG 透明图压缩时保留透明通道 |
| HEIC、PDF | ImageIO、PDFKit 和 Core Graphics。PDF 转 PNG 也会执行无损优化 |
| MP4 | [FFmpeg](https://github.com/FFmpeg/FFmpeg) 对兼容的 H.264、HEVC 和 AAC 优先复制码流。其他视频采用 H.264 转码。只保留首个视频轨和音频轨 |
| 视频压缩 | 标准档保留分辨率，优先 H.264。紧凑和极小档优先 HEVC，分别限制到 1280×720 和 854×480，竖屏对调长短边。优先 VideoToolbox，失败时尝试 libx264 |
| GIF、音频 | GIF 使用两遍调色板生成和变化区域抖动。MP3 兼容音轨直接提取，其他音轨用 LAME。WAV 根据可识别的源位深选择 PCM |

原尺寸图片压缩和保留音轨的视频压缩会跳过没有变小的副本。指定图片缩放或视频静音时优先执行指定操作。图片质量百分比是编码参数，不代表文件缩小的百分比。

## 本机抽测

以下数字来自同一组样本，单位为字节。压缩率依赖文件内容，跨设备处理时间也会变化。

| 样本 | 对照 | 调整后 | 检查 |
| --- | ---: | ---: | --- |
| 1192×494 面板截图转 PNG | 123504 | 80703 | 输入和输出解码为 RGBA 后逐像素哈希相同 |
| 同图转 JPG | 71118 | 59836 | 相同 ImageIO 质量，再优化熵编码 |
| 透明截图均衡压缩 | 123066 | 27640 | WebP 有损，解码后保留透明通道 |
| 3 秒测试视频紧凑档 | 554763 | 486353 | 与缩放后源视频相比，SSIM 从 0.98936 变为 0.98913 |
| 混合目录 ZIP | 411583 | 410870 | 解包比对通过 |
| 同目录 7Z | 403501 | 403250 | 解包比对通过 |
| 同目录 TAR.GZ | 409188 | 408357 | 解包比对通过 |
| 同目录 TAR.XZ | 403860 | 403588 | 解包比对通过 |

目录包括两张 PNG、Swift 源码和中文名称的 Markdown 文件。对照使用系统 zip 或 tar 默认压缩参数。视频使用 FFmpeg testsrc2，1440×810，30 fps，静音 AAC 轨。转封装前后视频和音频码流哈希均相同。
