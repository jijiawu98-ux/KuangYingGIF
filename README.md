# 框影 GIF

把想留的那几秒做成 GIF，手里已有的动图也能拖进来改。

**[下载 macOS 版](https://github.com/jijiawu98-ux/KuangYingGIF/releases/latest)** · Apple 芯片 Mac，macOS 15+

拖入视频或 GIF，拉时间轴选一段，再框一下要留下的画面。点「加字」可以给 GIF 写一行字，直接在画面上拖动位置。视频还可以剪成 MP4 或导出 Live Photo。

GIF 支持有损和无损压缩。选「微信表情 · 900 KB」或填上限，框影会试几档画质。点「预览 GIF」能看成品和实际大小，也能直接拖出文件。

`空格` 播放或暂停 · `←` / `→` 逐帧 · `I` / `O` 标记入点和出点 · `⌘↑` / `⌘↓` 缩放时间轴 · `⌘⇧S` 框选截图 · `⌘⇧R` 框选录屏

## 从源码构建

使用带 macOS 26 或更新 SDK 的 Xcode，运行 `bash build.sh`。应用在 `.build/框影 GIF.app`。

GIF 压缩用的是 Gifsicle 1.98，源码和 GPL-2.0 许可证随附。 [Gifsicle 项目](https://www.lcdf.org/gifsicle/)
