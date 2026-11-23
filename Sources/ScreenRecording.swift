import AppKit
import ImageIO
import ScreenCaptureKit
import SwiftUI
import UniformTypeIdentifiers

struct ScreenRegion {
    let display: CGDirectDisplayID
    let rect: CGRect

    @MainActor
    func captureSource() async throws -> (SCContentFilter, SCStreamConfiguration) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let screen = content.displays.first(where: { $0.displayID == display }) else {
            throw MediaProblem(message: "找不到刚才框选的显示器，请重新选择。")
        }
        let ownPID = ProcessInfo.processInfo.processIdentifier
        let excluded = content.applications.filter { $0.processID == ownPID }
        let filter = SCContentFilter(display: screen, excludingApplications: excluded, exceptingWindows: [])
        let configuration = SCStreamConfiguration()
        configuration.sourceRect = rect
        let scale = CGFloat(filter.pointPixelScale)
        configuration.width = max(1, Int((rect.width * scale).rounded()))
        configuration.height = max(1, Int((rect.height * scale).rounded()))
        return (filter, configuration)
    }

    @MainActor
    func screenshot() async throws -> CGImage {
        let (filter, configuration) = try await captureSource()
        configuration.showsCursor = false
        return try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
    }
}

func writeScreenshot(_ image: CGImage, to url: URL) throws {
    let data = NSMutableData()
    guard let writer = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else {
        throw MediaProblem(message: "无法创建 PNG 文件。")
    }
    CGImageDestinationAddImage(writer, image, nil)
    guard CGImageDestinationFinalize(writer) else {
        throw MediaProblem(message: "PNG 编码失败。")
    }
    try (data as Data).write(to: url, options: .atomic)
}

@MainActor
final class RegionPicker {
    private var windows: [PickerWindow] = []
    private var completion: ((ScreenRegion?) -> Void)?

    func show(recording: Bool, completion: @escaping (ScreenRegion?) -> Void) {
        self.completion = completion
        for screen in NSScreen.screens {
            let key = NSDeviceDescriptionKey("NSScreenNumber")
            guard let number = screen.deviceDescription[key] as? NSNumber else { continue }
            let window = PickerWindow(contentRect: screen.frame, styleMask: .borderless,
                                      backing: .buffered, defer: false)
            window.isOpaque = false
            window.title = recording ? "框选录制区域" : "框选截图区域"
            window.backgroundColor = .clear
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
            window.sharingType = .none

            let view = RegionView(frame: CGRect(origin: .zero, size: screen.frame.size))
            view.instruction = recording ? "拖动框选录制区域  ·  Esc 取消" : "拖动框选截图区域  ·  Esc 取消"
            view.setAccessibilityElement(true)
            view.setAccessibilityRole(.group)
            view.setAccessibilityLabel(view.instruction)
            view.scale = screen.backingScaleFactor
            view.onFinish = { [weak self] rect in
                self?.finish(rect.map {
                    ScreenRegion(display: number.uint32Value, rect: $0)
                })
            }
            window.contentView = view
            window.setFrame(screen.frame, display: true)
            window.orderFrontRegardless()
            windows.append(window)
        }

        let mouse = NSEvent.mouseLocation
        if let window = windows.first(where: { $0.frame.contains(mouse) }) ?? windows.first {
            NSApp.activate()
            window.makeKeyAndOrderFront(nil)
            window.makeFirstResponder(window.contentView)
        } else {
            finish(nil)
        }
    }

    private func finish(_ region: ScreenRegion?) {
        for window in windows { window.orderOut(nil) }
        windows.removeAll()
        let handler = completion
        completion = nil
        handler?(region)
    }
}

private final class PickerWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

private final class RegionView: NSView {
    var onFinish: (CGRect?) -> Void = { _ in }
    var instruction = ""
    var scale: CGFloat = 1
    private var anchor: CGPoint?
    private var selection = CGRect.zero

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .crosshair)
    }

    override func keyDown(with event: NSEvent) {
        if event.keyCode == 53 {
            onFinish(nil)
        } else {
            super.keyDown(with: event)
        }
    }

    override func rightMouseDown(with event: NSEvent) {
        onFinish(nil)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        anchor = convert(event.locationInWindow, from: nil)
        selection = .zero
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        updateSelection(event)
    }

    override func mouseUp(with event: NSEvent) {
        updateSelection(event)
        anchor = nil
        if selection.width >= 8, selection.height >= 8 {
            onFinish(selection)
        } else {
            selection = .zero
            needsDisplay = true
        }
    }

    private func updateSelection(_ event: NSEvent) {
        guard let anchor else { return }
        let point = convert(event.locationInWindow, from: nil)
        let rect = CGRect(x: min(anchor.x, point.x), y: min(anchor.y, point.y),
                          width: abs(point.x - anchor.x), height: abs(point.y - anchor.y))
        selection = rect.integral.intersection(bounds)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        NSColor.black.withAlphaComponent(0.43).setFill()
        NSBezierPath(rect: bounds).fill()
        if !selection.isEmpty {
            NSGraphicsContext.current?.cgContext.clear(selection)
            let stroke = NSBezierPath(rect: selection.insetBy(dx: 0.6, dy: 0.6))
            NSColor(red: 0.40, green: 0.88, blue: 0.79, alpha: 1).setStroke()
            stroke.lineWidth = 1.5
            stroke.stroke()
            let label = "\(Int(selection.width * scale)) × \(Int(selection.height * scale))"
            drawLabel(label, centeredAt: min(bounds.maxX - 70, max(70, selection.midX)),
                      y: selection.minY > 48 ? selection.minY - 34 : selection.maxY + 8)
        } else {
            drawLabel(instruction, centeredAt: bounds.midX, y: 60)
        }
    }

    private func drawLabel(_ text: String, centeredAt x: CGFloat, y: CGFloat) {
        let attributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 13, weight: .semibold),
            .foregroundColor: NSColor.white
        ]
        let size = text.size(withAttributes: attributes)
        let frame = CGRect(x: x - size.width / 2 - 11, y: min(y, bounds.maxY - size.height - 22),
                           width: size.width + 22, height: size.height + 12)
        NSColor(calibratedWhite: 0.08, alpha: 0.92).setFill()
        NSBezierPath(roundedRect: frame, xRadius: 8, yRadius: 8).fill()
        text.draw(at: CGPoint(x: frame.minX + 11, y: frame.minY + 6), withAttributes: attributes)
    }
}

enum CaptureEvent: Sendable {
    case started, finished, outputFailed(String), streamStopped(String)
}

private final class RecordingEvents: NSObject, SCRecordingOutputDelegate, SCStreamDelegate {
    let send: @Sendable (CaptureEvent) -> Void

    init(_ send: @escaping @Sendable (CaptureEvent) -> Void) {
        self.send = send
    }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        send(.started)
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        send(.finished)
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: Error) {
        send(.outputFailed(error.localizedDescription))
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        send(.streamStopped(error.localizedDescription))
    }
}

@MainActor
final class ScreenRecording {
    let stream: SCStream
    let url: URL
    private let events: RecordingEvents
    private let output: SCRecordingOutput
    private var stopRequested = false

    init(region: ScreenRegion, url: URL, send: @escaping @Sendable (CaptureEvent) -> Void) async throws {
        self.url = url
        let (filter, configuration) = try await region.captureSource()
        let fit = min(1, 2560 / Double(max(configuration.width, configuration.height)))
        configuration.width = max(2, Int(Double(configuration.width) * fit) / 2 * 2)
        configuration.height = max(2, Int(Double(configuration.height) * fit) / 2 * 2)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.showsCursor = true
        configuration.capturesAudio = false
        configuration.captureMicrophone = false
        let events = RecordingEvents(send)
        self.events = events
        stream = SCStream(filter: filter, configuration: configuration, delegate: events)

        let destination = SCRecordingOutputConfiguration()
        destination.outputURL = url
        destination.outputFileType = .mp4
        destination.videoCodecType = .h264
        output = SCRecordingOutput(configuration: destination, delegate: events)
        try stream.addRecordingOutput(output)
    }

    func stop() async throws {
        guard !stopRequested else { return }
        stopRequested = true
        do {
            try await stream.stopCapture()
        } catch {
            // Give the recording output a chance to finalize if the stream could not stop.
            try? stream.removeRecordingOutput(output)
            try? await stream.stopCapture()
            throw error
        }
    }
}

@MainActor
func makeRecordingPanel(on displayID: CGDirectDisplayID, stop: @escaping () -> Void) -> NSPanel {
    let panel = NSPanel(contentRect: CGRect(x: 0, y: 0, width: 154, height: 44),
                        styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    panel.isOpaque = false
    panel.backgroundColor = .clear
    panel.hasShadow = true
    panel.level = .statusBar
    panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
    panel.hidesOnDeactivate = false
    panel.sharingType = .none
    panel.isReleasedWhenClosed = false
    let started = Date()
    panel.contentView = NSHostingView(rootView:
        HStack(spacing: 8) {
            Circle().fill(.red).frame(width: 7, height: 7).accessibilityHidden(true)
            Text(started, style: .timer)
                .font(.system(.callout, design: .monospaced, weight: .semibold))
            Button(action: stop) {
                Label("停止", systemImage: "stop.fill").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.bordered)
            .tint(.red)
            .controlSize(.small)
        }
        .foregroundStyle(.white)
        .frame(width: 154, height: 44)
        .background(Color(white: 0.11), in: RoundedRectangle(cornerRadius: 12))
        .preferredColorScheme(.dark)
    )
    let screen = NSScreen.screens.first {
        ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == displayID
    } ?? NSScreen.main
    if let visible = screen?.visibleFrame {
        panel.setFrameOrigin(CGPoint(x: visible.maxX - 170, y: visible.maxY - 55))
    }
    panel.orderFrontRegardless()
    return panel
}
