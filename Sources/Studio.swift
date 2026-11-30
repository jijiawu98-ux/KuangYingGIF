import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

@MainActor
final class Studio: ObservableObject {
    enum ExportFormat: String {
        case gif = "GIF"
        case video = "视频"
        case livePhoto = "Live Photo"
    }

    enum Activity: Equatable {
        case idle, dialog, loading, selecting, starting, recording, finishing
        case preparingGIF
        case exporting(ExportFormat)
    }

    enum GIFSizeMode: String, CaseIterable {
        case manual = "手动设置"
        case weChat = "微信表情 · 900 KB"
        case custom = "自定义上限"
    }

    private struct GIFSelection: Equatable {
        let clipID: UUID
        let range: ClosedRange<Double>
        let crop: VideoCrop?
        let caption: GIFCaption?
        let settings: GIFSettings
    }

    let player = AVPlayer()
    @Published private(set) var clip: Clip?
    @Published private(set) var crop: VideoCrop? {
        didSet { if crop != oldValue { discardShortVideoEstimate() } }
    }
    @Published private(set) var timeline: TimelineState? {
        didSet { if timeline?.range != oldValue?.range { discardShortVideoEstimate() } }
    }
    @Published private(set) var position = 0.0
    @Published private(set) var playing = false
    @Published private(set) var activity = Activity.idle {
        didSet { if activity != .idle { discardShortVideoEstimate() } }
    }
    @Published private(set) var progress = 0.0
    @Published var problem: String?
    @Published private(set) var recentFile: URL?
    @Published private(set) var recoveredRecording: URL?
    @Published var fps = 15
    @Published var maximumWidth = 720
    @Published var importedGIFFPS = 0
    @Published var importedGIFWidth = 0
    @Published var compression = GIFCompression.lossless
    @Published var gifSizeMode = GIFSizeMode.manual
    @Published var gifLimitKB = "900"
    @Published var caption = GIFCaption()
    @Published var editingText = false
    @Published var loopSelection = false
    @Published var previewedGIF: GIFWriter.Prepared?
    @Published private var preparedGIF: (selection: GIFSelection, result: GIFWriter.Prepared)?

    weak var window: NSWindow?
    private var playbackObserver: Any?
    private var playbackEndObserver: AnyCancellable?
    private var trackingSteppedTime = false
    private var gifPlayback: Task<Void, Never>?
    private var ownedVideo: URL?
    private var exportTask: Task<Void, Never>?
    private var shortVideoEstimate: Task<VideoWriter.Estimate, Error>?

    private let regionPicker = RegionPicker()
    private var recording: ScreenRecording?
    private var recordingID: UUID?
    private var finishingRecordings: [UUID: ScreenRecording] = [:]
    private var recordingPanel: NSPanel?
    private var captureDeadline: Task<Void, Never>?

    var canEdit: Bool { activity == .idle && clip != nil && previewedGIF == nil }
    var canExportGIF: Bool { canEdit && gifSettings != nil }
    var canExportVideo: Bool { canEdit && clip?.gif == nil }
    var activeCaption: GIFCaption? { caption.hasText ? caption : nil }
    var gifMaximumWidth: Int { clip?.gif == nil ? maximumWidth : importedGIFWidth }
    var gifSettings: GIFSettings? {
        switch gifSizeMode {
        case .manual:
            return .manual(fps: clip?.gif == nil ? fps : importedGIFFPS, maximumWidth: gifMaximumWidth,
                           compression: compression)
        case .weChat:
            return .limited(bytes: 900_000)
        case .custom:
            guard let kilobytes = Int(gifLimitKB.trimmingCharacters(in: .whitespacesAndNewlines)),
                  kilobytes > 0, kilobytes <= Int.max / 1_000 else { return nil }
            return .limited(bytes: kilobytes * 1_000)
        }
    }

    private var gifSelection: GIFSelection? {
        guard let clip, let range = timeline?.range, let settings = gifSettings else { return nil }
        return GIFSelection(clipID: clip.id, range: range, crop: crop, caption: activeCaption, settings: settings)
    }

    var currentGIF: GIFWriter.Prepared? {
        guard let preparedGIF, preparedGIF.selection == gifSelection else { return nil }
        return preparedGIF.result
    }

    var title: String {
        if ownedVideo != nil { return "屏幕录制" }
        return clip?.url.deletingPathExtension().lastPathComponent ?? ""
    }
    private var gifTitle: String { clip?.gif == nil ? title : title + "-编辑" }

    init() {
        player.preventsDisplaySleepDuringVideoPlayback = false
        playbackObserver = player.addPeriodicTimeObserver(
            forInterval: CMTime(value: 1, timescale: 30), queue: .main
        ) { [weak self] time in
            MainActor.assumeIsolated { self?.updatePlayback(time) }
        }
    }

    deinit {
        gifPlayback?.cancel()
        shortVideoEstimate?.cancel()
        if let playbackObserver { player.removeTimeObserver(playbackObserver) }
        if let ownedVideo { try? FileManager.default.removeItem(at: ownedVideo) }
    }

    func openMedia() {
        guard activity == .idle, previewedGIF == nil else { return }
        let panel = NSOpenPanel()
        panel.title = "打开视频或 GIF"
        panel.allowedContentTypes = [.movie, .video, .gif]
        panel.canChooseDirectories = false
        activity = .dialog
        if panel.runModal() == .OK, let url = panel.url {
            importMedia(url)
        } else {
            activity = .idle
        }
    }

    @discardableResult
    func dropMedia(_ urls: [URL]) -> Bool {
        guard activity == .idle, previewedGIF == nil, let url = urls.first, url.isFileURL else { return false }
        importMedia(url)
        return true
    }

    private func importMedia(_ url: URL, isRecording: Bool = false) {
        activity = .loading
        pause()
        Task {
            defer { activity = .idle }
            do {
                let newClip = try await Clip.load(url)
                let previousRecording = ownedVideo
                let item = newClip.gif == nil ? AVPlayerItem(url: url) : nil
                player.replaceCurrentItem(with: item)
                playbackEndObserver = item.map { item in
                    NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification, object: item)
                        .receive(on: DispatchQueue.main)
                        .sink { [weak self, weak item] _ in
                            guard let self, let item, player.currentItem === item else { return }
                            playbackEnded()
                        }
                }
                crop = nil
                caption = GIFCaption()
                clip = newClip
                timeline = TimelineState(duration: newClip.duration, minimumSelection: newClip.gif == nil ? 0.02 : 0.01)
                ownedVideo = isRecording ? url : nil
                recentFile = nil
                preparedGIF = nil
                seek(to: 0)
                if let previousRecording, previousRecording != url {
                    try? FileManager.default.removeItem(at: previousRecording)
                }
            } catch {
                let recovery = isRecording && preserveRecording(url) ? "\n原文件已保留，可点「录屏素材」查看。" : ""
                problem = "打开素材失败。\n\(error.localizedDescription)\(recovery)"
            }
        }
    }

    func seek(to value: Double) {
        guard let clip else { return }
        pause()
        position = min(clip.duration, max(0, value))
        guard clip.gif == nil else { return }
        let lastFrameTime = max(0, clip.duration - 1 / Double(mediaTimescale))
        player.seek(to: clip.time(min(position, lastFrameTime)), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func setCrop(_ value: VideoCrop?) {
        guard canEdit, crop != value else { return }
        pause()
        crop = value
    }

    func setLower(_ value: Double) {
        guard canEdit, var state = timeline else { return }
        state.setLower(value)
        timeline = state
        seek(to: state.lower)
    }

    func setUpper(_ value: Double) {
        guard canEdit, var state = timeline else { return }
        state.setUpper(value)
        timeline = state
        seek(to: state.upper)
    }

    func zoom(by factor: Double) {
        guard canEdit else { return }
        timeline?.zoom(by: factor, around: position)
    }

    func resetZoom() { timeline?.resetZoom() }
    func pan(to value: Double) { timeline?.pan(to: value) }

    func stepFrame(_ direction: Int) {
        guard canEdit, !editingText, let clip else { return }
        if let gif = clip.gif {
            let current = position == clip.duration ? gif.frameStarts.count : gif.index(at: position)
            let next = min(gif.frameStarts.count - 1, max(0, current + direction))
            seek(to: gif.frameStarts[next])
            keepPlayheadVisible()
            return
        }
        guard let item = player.currentItem,
              direction < 0 ? item.canStepBackward : item.canStepForward else { return }
        pause()
        trackingSteppedTime = true
        item.step(byCount: direction)
        updatePlayback(item.currentTime())
    }

    func togglePlayback() {
        guard canEdit, let clip, let timeline else { return }
        if playing {
            pause()
            return
        }
        let endTolerance = clip.gif == nil ? 0.03 : 0
        if !timeline.range.contains(position) || position >= timeline.upper - endTolerance {
            seek(to: timeline.lower)
        }
        playing = true
        if clip.gif != nil {
            playGIF(in: timeline.range)
            return
        }
        trackingSteppedTime = false
        player.currentItem?.forwardPlaybackEndTime = clip.time(timeline.upper)
        player.play()
    }

    private func pause() {
        playing = false
        trackingSteppedTime = false
        gifPlayback?.cancel()
        gifPlayback = nil
        player.pause()
        player.currentItem?.forwardPlaybackEndTime = .invalid
    }

    private func playGIF(in range: ClosedRange<Double>) {
        var from = position
        var start = ContinuousClock.now
        gifPlayback = Task { [weak self] in
            while !Task.isCancelled, self != nil {
                let now = ContinuousClock.now
                let elapsed = (now - start).components
                let time = from + Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
                if time >= range.upperBound {
                    guard self?.loopSelection == true else {
                        self?.pause()
                        self?.position = range.upperBound
                        self?.keepPlayheadVisible()
                        return
                    }
                    let length = range.upperBound - range.lowerBound
                    from = range.lowerBound + (time - range.upperBound).truncatingRemainder(dividingBy: length)
                    start = now
                    self?.position = from
                } else {
                    self?.position = time
                }
                self?.keepPlayheadVisible()
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func updatePlayback(_ time: CMTime) {
        guard playing || trackingSteppedTime, let clip else { return }
        let seconds = (trackingSteppedTime ? player.currentTime() : time).seconds
        guard seconds.isFinite else { return }
        position = min(clip.duration, max(0, seconds - clip.sourceStart))
        keepPlayheadVisible()
    }

    private func keepPlayheadVisible() {
        guard let timeline else { return }
        if timeline.canZoomOut && !(timeline.origin...(timeline.origin + timeline.span)).contains(position) {
            self.timeline?.pan(to: position - timeline.span / 4)
        }
    }

    private func playbackEnded() {
        guard playing, let clip, let timeline,
              player.currentTime().seconds >= clip.sourceStart + timeline.upper - 0.03 else { return }
        if loopSelection {
            position = timeline.lower
            player.seek(to: clip.time(timeline.lower), toleranceBefore: .zero, toleranceAfter: .zero)
            player.play()
        } else {
            pause()
            position = timeline.upper
        }
        keepPlayheadVisible()
    }

    func exportGIF() { export(.gif) }
    func exportVideo() { export(.video) }
    func exportLivePhoto() { export(.livePhoto) }

    func previewGIF() {
        guard canExportGIF, let clip, let selection = gifSelection else { return }
        pause()
        if let currentGIF {
            previewedGIF = currentGIF
            return
        }
        runExport(.preparingGIF, failureMessage: "GIF 预览失败。") { update in
            self.previewedGIF = try await self.prepareGIF(clip: clip, selection: selection, progress: update)
        }
    }

    func saveGIFPreview(_ gif: GIFWriter.Prepared) {
        let source = clip?.url
        guard activity == .idle, let url = exportDestination(for: .gif, name: gif.url.deletingPathExtension().lastPathComponent)
        else { return }
        previewedGIF = nil
        runExport(.exporting(.gif), failureMessage: "GIF 保存失败。") { _ in
            try await gif.save(to: url, preserving: source)
            self.recentFile = url
        }
    }

    func shortVideoForEstimate(clip: Clip, range: ClosedRange<Double>, crop: VideoCrop?) async throws -> VideoWriter.Estimate {
        try Task.checkCancellation()
        guard canEdit, self.clip?.id == clip.id, timeline?.range == range, self.crop == crop else {
            throw CancellationError()
        }
        let task = shortVideoEstimate ?? Task(priority: .utility) {
            try await VideoWriter.encodeEstimate(clip: clip, range: range, crop: crop)
        }
        shortVideoEstimate = task
        let result = await task.result
        if case .failure = result, shortVideoEstimate == task { shortVideoEstimate = nil }
        try Task.checkCancellation()
        return try result.get()
    }

    private func discardShortVideoEstimate() {
        shortVideoEstimate?.cancel()
        shortVideoEstimate = nil
    }

    private func export(_ format: ExportFormat) {
        guard canEdit, let clip, let range = timeline?.range else { return }
        guard format == .gif || clip.gif == nil else { return }
        let name = title
        let playhead = position
        let crop = crop
        let selection = gifSelection
        guard format != .gif || selection != nil else { return }
        guard let url = exportDestination(for: format, name: format == .gif ? gifTitle : name) else { return }
        recentFile = nil
        runExport(.exporting(format), failureMessage: "\(format.rawValue) 导出失败。") { update in
            var result = url
            switch format {
            case .gif:
                guard let selection else { return }
                let gif = try await self.prepareGIF(clip: clip, selection: selection, progress: update)
                try await gif.save(to: url, preserving: clip.url)
            case .video:
                try await VideoWriter.write(clip: clip, range: range, crop: crop, to: url, progress: update)
            case .livePhoto:
                result = try await LivePhotoWriter.write(clip: clip, range: range, playhead: playhead,
                                                         crop: crop, in: url, name: name, progress: update)
            }
            self.recentFile = result
        }
    }

    private func prepareGIF(
        clip: Clip, selection: GIFSelection, progress: @Sendable (Double) async -> Void
    ) async throws -> GIFWriter.Prepared {
        try Task.checkCancellation()
        if let preparedGIF, preparedGIF.selection == selection {
            return preparedGIF.result
        }
        let result = try await GIFWriter.prepare(clip: clip, range: selection.range, settings: selection.settings,
                                                 crop: selection.crop, name: gifTitle, caption: selection.caption, progress: progress)
        try Task.checkCancellation()
        preparedGIF = (selection, result)
        return result
    }

    private func exportDestination(for format: ExportFormat, name: String) -> URL? {
        let panel: NSSavePanel
        if format == .livePhoto {
            let picker = NSOpenPanel()
            picker.title = "选择 Live Photo 的保存位置"
            picker.prompt = "导出到这里"
            picker.message = "将创建包含配对 JPG 和 MOV 的文件夹。"
            picker.canChooseDirectories = true
            picker.canChooseFiles = false
            panel = picker
        } else {
            let saver = NSSavePanel()
            saver.title = format == .gif ? "保存 GIF" : "保存剪辑视频"
            saver.allowedContentTypes = [format == .gif ? .gif : .mpeg4Movie]
            saver.nameFieldStringValue = name + (format == .gif ? ".gif" : "-剪辑.mp4")
            panel = saver
        }
        panel.canCreateDirectories = true
        pause()
        activity = .dialog
        defer { activity = .idle }
        return panel.runModal() == .OK ? panel.url : nil
    }

    private typealias ExportProgress = @Sendable (Double) async -> Void

    private func runExport(
        _ activity: Activity, failureMessage: String,
        operation: @escaping @MainActor (@escaping ExportProgress) async throws -> Void
    ) {
        progress = 0
        self.activity = activity
        exportTask = Task {
            defer {
                self.activity = .idle
                exportTask = nil
            }
            do {
                try await operation { [weak self] value in
                    await self?.setProgress(value)
                }
            } catch is CancellationError {
                return
            } catch {
                problem = "\(failureMessage)\n\(error.localizedDescription)"
            }
        }
    }

    private func setProgress(_ value: Double) { progress = value }
    func cancelExport() { exportTask?.cancel() }

    func recordOrStop() {
        if activity == .recording {
            stopRecording()
            return
        }
        selectRegion(recording: true)
    }

    func captureScreenshot() { selectRegion(recording: false) }

    private func selectRegion(recording: Bool) {
        guard activity == .idle, previewedGIF == nil else { return }
        pause()
        activity = .selecting
        window?.orderOut(nil)
        regionPicker.show(recording: recording) { [weak self] region in
            guard let self else { return }
            guard let region else {
                activity = .idle
                showWindow()
                return
            }
            guard CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess() else {
                activity = .idle
                showWindow()
                problem = "截图和录屏需要屏幕录制权限。请在「系统设置 → 隐私与安全性 → 屏幕与系统音频录制」允许框影 GIF，然后重新打开应用。"
                return
            }
            if recording {
                startRecording(region)
            } else {
                saveScreenshot(region)
            }
        }
    }

    private func saveScreenshot(_ region: ScreenRegion) {
        activity = .starting
        Task {
            defer { activity = .idle }
            do {
                let image = try await region.screenshot()
                showWindow()
                let panel = NSSavePanel()
                panel.title = "保存截图"
                panel.allowedContentTypes = [.png]
                panel.canCreateDirectories = true
                panel.nameFieldStringValue = "截图.png"
                activity = .dialog
                if panel.runModal() == .OK, let url = panel.url {
                    try writeScreenshot(image, to: url)
                    recentFile = url
                }
            } catch {
                showWindow()
                problem = "截图失败。\n\(error.localizedDescription)"
            }
        }
    }

    private func startRecording(_ region: ScreenRegion) {
        activity = .starting
        let id = UUID()
        recordingID = id
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("KuangYing-\(id).mp4")
        startDeadline(id, seconds: 15, message: "录制启动超时，请重试。")
        Task {
            do {
                let newRecording = try await ScreenRecording(region: region, url: url) { [weak self] event in
                    Task { @MainActor in self?.handleCapture(event, id: id, display: region.display) }
                }
                guard recordingID == id else { return }
                recording = newRecording
                try await newRecording.stream.startCapture()
                if finishingRecordings[id] != nil { try? await newRecording.stop() }
            } catch {
                failCapture(id: id, message: "无法开始录屏。\n\(error.localizedDescription)", awaitingOutput: false)
            }
        }
    }

    private func stopRecording() {
        guard activity == .recording, let recording, let id = recordingID else { return }
        activity = .finishing
        recordingPanel?.orderOut(nil)
        startDeadline(id, seconds: 20, message: "等待录屏文件写入超时。")
        Task {
            do {
                try await recording.stop()
            } catch {
                failCapture(id: id, message: "录制中断。\n\(error.localizedDescription)", awaitingOutput: true)
            }
        }
    }

    private func handleCapture(_ event: CaptureEvent, id: UUID, display: CGDirectDisplayID) {
        guard recordingID == id else {
            guard let recording = finishingRecordings[id] else { return }
            switch event {
            case .started:
                Task { try? await recording.stop() }
            case .finished, .outputFailed:
                finishingRecordings[id] = nil
                preserveRecording(recording.url)
            case .streamStopped:
                break
            }
            return
        }
        switch event {
        case .started:
            guard activity == .starting else { return }
            captureDeadline?.cancel()
            activity = .recording
            recordingPanel = makeRecordingPanel(on: display) { [weak self] in self?.stopRecording() }
        case .finished:
            guard let recording else { return }
            let stoppedByApp = activity == .finishing
            resetCapture()
            if !stoppedByApp {
                Task { try? await recording.stop() }
            }
            showWindow()
            importMedia(recording.url, isRecording: true)
        case .outputFailed(let message):
            failCapture(id: id, message: "录制未完成。\n\(message)", awaitingOutput: false)
        case .streamStopped(let message):
            failCapture(id: id, message: "录制中断。\n\(message)", awaitingOutput: true)
        }
    }

    private func startDeadline(_ id: UUID, seconds: Int, message: String) {
        captureDeadline?.cancel()
        captureDeadline = Task {
            do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
            failCapture(id: id, message: message, awaitingOutput: true)
        }
    }

    private func failCapture(id: UUID, message: String, awaitingOutput: Bool) {
        guard recordingID == id else { return }
        let interrupted = recording
        resetCapture()
        var recovery = ""
        if let interrupted {
            let fileExists = preserveRecording(interrupted.url)
            if awaitingOutput {
                // The stream can stop before the recording output finishes writing its file.
                finishingRecordings[id] = interrupted
                recovery = "\n若系统完成写入，可点「录屏素材」查看。"
                Task { [weak self] in
                    try? await Task.sleep(for: .seconds(30))
                    guard let self, let pending = finishingRecordings.removeValue(forKey: id) else { return }
                    preserveRecording(pending.url)
                }
            } else {
                Task { try? await interrupted.stop() }
                if fileExists { recovery = "\n已有录屏文件已保留，可点「录屏素材」查看。" }
            }
        }
        activity = .idle
        showWindow()
        problem = message + recovery
    }

    @discardableResult
    private func preserveRecording(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        recoveredRecording = url
        return true
    }

    private func resetCapture() {
        captureDeadline?.cancel()
        captureDeadline = nil
        recordingPanel?.orderOut(nil)
        recordingPanel = nil
        recordingID = nil
        recording = nil
    }

    private func showWindow() {
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
}
