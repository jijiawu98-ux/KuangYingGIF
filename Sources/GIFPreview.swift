import AppKit
import AVFoundation
import SwiftUI

func gifSizeLabel(_ bytes: Int) -> String {
    ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .decimal)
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
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("GIF 预览").font(.headline)
                Spacer()
                Text("\(Int(gif.size.width)) × \(Int(gif.size.height)) · \(gifSizeLabel(gif.bytes))")
                    .font(.callout.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            DraggableGIF(gif: gif)
                .frame(width: 510, height: min(350, max(145, 510 * gif.size.height / gif.size.width)))
                .background { Checkerboard() }
                .clipShape(RoundedRectangle(cornerRadius: 12))
                .help("拖动预览可把 GIF 文件放到其他窗口")
            HStack {
                Label("拖动预览可分享 GIF", systemImage: "hand.draw")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Spacer()
                Button("关闭") { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存 GIF…", action: save)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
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
