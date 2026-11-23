# 框影 GIF

把视频里想留的那几秒，做成 GIF。

**[下载 macOS 版](https://github.com/jijiawu98-ux/KuangYingGIF/releases/latest)** · Apple 芯片 Mac，macOS 15+

把视频拖进来，拉时间轴选一段，再在预览里框一下。底部能看预计大小，导出时可以选 GIF、MP4 或 Live Photo。GIF 压缩可选有损或无损。

`空格` 播放或暂停 · `⌘↑` / `⌘↓` 缩放时间轴 · `⌘⇧S` 框选截图 · `⌘⇧R` 框选录屏

## 从源码构建

使用带 macOS 26 或更新 SDK 的 Xcode，运行 `bash build.sh`。应用在 `.build/框影 GIF.app`。

GIF 压缩用的是 Gifsicle 1.98，源码和 GPL-2.0 许可证随附。 [Gifsicle 项目](https://www.lcdf.org/gifsicle/)
