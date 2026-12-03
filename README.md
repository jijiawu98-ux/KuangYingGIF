# 框影 GIF

把想留的那几秒做成 GIF，手里已有的动图也能拖进来改。

**[下载 macOS 版](https://github.com/jijiawu98-ux/KuangYingGIF/releases/latest)** · Apple 芯片 Mac，macOS 15+

拖入视频或 GIF，拉时间轴选一段，再框一下要留下的画面。裁剪可锁定 1:1、16:9、3:4 或 9:16。GIF 可以加字、变速、倒放或往返播放。视频还可以剪成 MP4 或导出 Live Photo。

GIF 支持有损和无损压缩。「聊天动图」保留画面比例，成品上限 2 MB。「添加表情」用 240 × 240 透明画布，成品上限 900 KB。预览里可以看实际尺寸和大小、按 `⌘C` 复制 GIF，或把原视频的同一选段导出为 MP4。

点「导出 Live」预览封面和动态画面。旁边的菜单可以「设为封面」，也能选保留原声或静音。传到 iPhone 时，先「存入照片」，再从 Mac「照片」的分享菜单隔空投送。

想从一条视频剪出几段，可以把每段「加入队列」，分别命名、选格式，再一起导出。

`空格` 播放或暂停 · `←` / `→` 逐帧 · `I` / `O` 标记入点和出点 · `⌘↑` / `⌘↓` 缩放时间轴 · `⌘⇧S` 框选截图 · `⌘⇧R` 框选录屏

## 从源码构建

使用带 macOS 26 或更新 SDK 的 Xcode，运行 `bash build.sh`。应用在 `.build/框影 GIF.app`。

GIF 压缩用的是 Gifsicle 1.98，源码和 GPL-2.0 许可证随附。 [Gifsicle 项目](https://www.lcdf.org/gifsicle/)
