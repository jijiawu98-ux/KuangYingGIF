import AppKit
import AVFoundation
import SwiftUI
import UniformTypeIdentifiers

func gifSizeLabel(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .decimal)
}

@MainActor
func copyGIF(_ url: URL, to pasteboard: NSPasteboard = .general) throws {
    let data = try Data(contentsOf: url, options: .mappedIfSafe)
    let item = NSPasteboardItem()
    guard item.setData(data, forType: NSPasteboard.PasteboardType(UTType.gif.identifier)) else {
        throw MediaProblem(message: "无法复制 GIF 数据。")
    }
    pasteboard.clearContents()
    guard pasteboard.writeObjects([item]) else {
        throw MediaProblem(message: "无法写入剪贴板。")
    }
}

struct AnimatedGIFPreview: View {
    let gif: AnimatedGIF
    let index: Int
    @State private var frame: CGImage?
    @State private var failed = false

    var body: some View {
        ZStack {
            Checkerboard()
            if let frame, !failed {
                Image(decorative: frame, scale: 1)
                    .resizable()
                    .scaledToFit()
            } else if failed {
                Text("无法显示这一帧").foregroundStyle(.secondary)
            }
        }
        .accessibilityLabel("GIF 画面")
        .task(id: index) {
            do {
                let image = try await gif.image(at: index, maximumSize: CGSize(width: 1600, height: 1600))
                try Task.checkCancellation()
                frame = image
                failed = false
            } catch {
                if !Task.isCancelled { failed = true }
            }
        }
    }
}

private struct Checkerboard: View {
    var body: some View {
        Canvas { context, size in
            let tile = 12.0
            var squares = Path()
            for y in stride(from: 0.0, to: size.height, by: tile) {
                let offset = Int(y / tile).isMultiple(of: 2) ? 0 : tile
                for x in stride(from: offset, to: size.width, by: tile * 2) {
                    squares.addRect(CGRect(x: x, y: y, width: tile, height: tile))
                }
            }
            context.fill(squares, with: .color(.primary.opacity(0.10)))
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityHidden(true)
    }
}

struct GIFPreviewSheet: View {
    let gif: GIFWriter.Prepared
    let save: () -> Void
    let saveVideo: (() -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var copied = false
    @State private var copyError = false

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("成品预览").font(.headline)
                Spacer()
                Text("\(Int(gif.size.width)) × \(Int(gif.size.height)) · \(gifSizeLabel(gif.bytes))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("实际尺寸 \(Int(gif.size.width)) × \(Int(gif.size.height))，实际大小 \(gifSizeLabel(gif.bytes))")
            }
            DraggableGIF(gif: gif)
                .frame(width: 510, height: min(350, max(145, 510 * gif.size.height / gif.size.width)))
                .background { Checkerboard() }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .help("拖动预览可把 GIF 文件放到其他窗口")
            HStack {
                Button {
                    do {
                        try copyGIF(gif.url)
                        copied = true
                    } catch {
                        copied = false
                        copyError = true
                    }
                } label: {
                    Label(copied ? "已复制 GIF" : "复制 GIF", systemImage: copied ? "checkmark" : "doc.on.doc")
                }
                .keyboardShortcut("c", modifiers: .command)
                if let saveVideo {
                    Button("导出同段 MP4…", action: saveVideo)
                        .help("从原视频导出同一选段和裁剪区域，保留音轨")
                }
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存 GIF…", action: save)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .alert("复制 GIF 失败", isPresented: $copyError) {
            Button("确定", role: .cancel) {}
        } message: {
            Text("可以先保存 GIF，再拖入要使用的窗口。")
        }
    }
}

private struct DraggableGIF: NSViewRepresentable {
    let gif: GIFWriter.Prepared

    func makeNSView(context: Context) -> ImageView {
        let view = ImageView(frame: .zero)
        view.gif = gif
        view.image = NSImage(contentsOf: gif.url)
        view.imageScaling = .scaleProportionallyUpOrDown
        view.animates = true
        view.setAccessibilityLabel("GIF 动画预览")
        return view
    }

    func updateNSView(_ view: ImageView, context: Context) {}

    final class ImageView: NSImageView, NSDraggingSource {
        var gif: GIFWriter.Prepared?
        private var dragging = false

        override func mouseDown(with event: NSEvent) {}

        override func mouseDragged(with event: NSEvent) {
            guard let gif, !dragging else { return }
            let location = convert(event.locationInWindow, from: nil)
            let bounds = CGRect(x: location.x - 56, y: location.y - 36, width: 112, height: 72)
            let item = NSDraggingItem(pasteboardWriter: gif.url as NSURL)
            item.setDraggingFrame(AVMakeRect(aspectRatio: gif.size, insideRect: bounds), contents: image)
            dragging = true
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
            .copy
        }

        func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
            dragging = false
        }
    }
}
