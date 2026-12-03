import AppKit
import AVFoundation
import Combine
import UniformTypeIdentifiers

@MainActor
final class Studio: ObservableObject {
    enum ExportFormat: String, CaseIterable, Sendable {
        case gif = "GIF"
        case video = "视频"
        case livePhoto = "Live Photo"

        var label: String { self == .video ? "MP4" : rawValue }

        var fileExtension: String? {
            switch self {
            case .gif: "gif"
            case .video: "mp4"
            case .livePhoto: nil
            }
        }
    }

    enum Activity: Equatable {
        case idle, dialog, loading, selecting, starting, recording, finishing
        case preparingGIF, preparingLive, savingToPhotos, exportingQueue
        case exporting(ExportFormat)
    }

    enum ExportNotice: Equatable {
        case saved(String), photos

        var text: String {
            switch self {
            case .saved(let message): message
            case .photos: "已存入照片"
            }
        }
    }

    enum GIFSizeMode: String, CaseIterable {
        case manual = "手动设置"
        case weChatChat = "聊天动图 · 2 MB"
        case weChatSticker = "添加表情 · 900 KB"
        case custom = "自定义上限"

        var isWeChatPreset: Bool { self == .weChatChat || self == .weChatSticker }

        var help: String {
            switch self {
            case .manual: "手动选择帧率、宽度和压缩方式"
            case .weChatChat: "用于微信聊天，保持画面比例，成品上限 2 MB"
            case .weChatSticker: "用于添加自定义表情，补成 240 × 240 透明画布，成品上限 900 KB"
            case .custom: "按输入的文件大小上限试压"
            }
        }
    }

    fileprivate struct GIFSelection: Equatable, Sendable {
        let clipID: UUID
        let range: ClosedRange<Double>
        let crop: VideoCrop?
        let caption: GIFCaption?
        let playback: GIFPlayback
        let settings: GIFSettings
    }

    fileprivate struct ExportSelection: Sendable {
        let range: ClosedRange<Double>
        let crop: VideoCrop?
        let live: LivePhotoWriter.Options
        let gif: GIFSelection?
    }

    struct QueuedExport: Identifiable, Sendable {
        let id = UUID()
        var name: String
        var format: ExportFormat
        let formats: [ExportFormat]
        fileprivate let selection: ExportSelection

        var range: ClosedRange<Double> { selection.range }

        fileprivate var filename: String { exportFileStem(name) }
    }

    let player = AVPlayer()
    @Published private(set) var clip: Clip?
    @Published private(set) var crop: VideoCrop? {
        didSet { if crop != oldValue { discardShortVideoEstimate() } }
    }
    @Published private(set) var timeline: TimelineState? {
        didSet {
            guard timeline?.range != oldValue?.range else { return }
            discardShortVideoEstimate()
            if let liveCover, timeline?.range.contains(liveCover) != true { self.liveCover = nil }
        }
    }
    @Published private(set) var position = 0.0
    @Published private(set) var playing = false
    @Published private(set) var activity = Activity.idle {
        didSet { if activity != .idle { discardShortVideoEstimate() } }
    }
    @Published private(set) var progress = 0.0
    @Published var problem: String?
    @Published private(set) var recentFile: URL?
    @Published private(set) var exportNotice: ExportNotice?
    @Published var queuedExports: [QueuedExport] = []
    @Published private(set) var recoveredRecording: URL?
    @Published var fps = 15
    @Published var maximumWidth = 720
    @Published var importedGIFFPS = 0
    @Published var importedGIFWidth = 0
    @Published var compression = GIFCompression.lossless
    @Published var gifSizeMode = GIFSizeMode.manual
    @Published var gifLimitKB = "900"
    @Published var caption = GIFCaption()
    @Published var gifOutputPlayback = GIFPlayback()
    @Published var editingText = false
    @Published var loopSelection = false
    @Published private(set) var liveCover: Double?
    @Published var liveIncludesSound = true
    @Published var previewedGIF: GIFWriter.Prepared?
    @Published var previewedLive: LivePhotoWriter.Prepared?
    @Published private var preparedGIF: (selection: GIFSelection, result: GIFWriter.Prepared)?

    weak var window: NSWindow?
    private var playbackObserver: Any?
    private var playbackEndObserver: AnyCancellable?
    private var trackingSteppedTime = false
    private var gifPlayback: Task<Void, Never>?
    private var ownedVideo: URL?
    private var exportTask: Task<Void, Never>?
    private var shortVideoEstimate: Task<VideoWriter.Estimate, Error>?
    private var nextSegment = 1

    private let regionPicker = RegionPicker()
    private var recording: ScreenRecording?
    private var recordingID: UUID?
    private var finishingRecordings: [UUID: ScreenRecording] = [:]
    private var recordingPanel: NSPanel?
    private var captureDeadline: Task<Void, Never>?

    private var showingExportPreview: Bool { previewedGIF != nil || previewedLive != nil }
    var canEdit: Bool { activity == .idle && clip != nil && !showingExportPreview }
    var canExportGIF: Bool { canEdit && gifSettings != nil }
    var canExportVideo: Bool { canEdit && clip?.gif == nil }
    var canQueueSelection: Bool { canExportVideo || canExportGIF }
    var canSetLiveCover: Bool { canExportVideo && timeline?.range.contains(position) == true }
    var liveOptions: LivePhotoWriter.Options {
        LivePhotoWriter.Options(coverTime: liveCover ?? position, includeSound: liveIncludesSound)
    }
    var activeCaption: GIFCaption? { caption.hasText ? caption : nil }
    var gifMaximumWidth: Int { clip?.gif == nil ? maximumWidth : importedGIFWidth }
    var gifSettings: GIFSettings? {
        switch gifSizeMode {
        case .manual:
            return .manual(fps: clip?.gif == nil ? fps : importedGIFFPS, maximumWidth: gifMaximumWidth,
                           compression: compression)
        case .weChatChat:
            return .limited(bytes: 2_000_000)
        case .weChatSticker:
            return .limited(bytes: 900_000, canvas: .sticker)
        case .custom:
            guard let kilobytes = Int(gifLimitKB.trimmingCharacters(in: .whitespacesAndNewlines)),
                  kilobytes > 0, kilobytes <= Int.max / 1_000 else { return nil }
            return .limited(bytes: kilobytes * 1_000)
        }
    }

    private var gifSelection: GIFSelection? {
        guard let clip, let range = timeline?.range, let settings = gifSettings else { return nil }
        return GIFSelection(clipID: clip.id, range: range, crop: crop, caption: activeCaption,
                            playback: gifOutputPlayback, settings: settings)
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
        guard activity == .idle, !showingExportPreview else { return }
        let panel = NSOpenPanel()
        panel.title = "打开视频或 GIF"
        panel.allowedContentTypes = [.movie, .video, .gif]
        panel.canChooseDirectories = false
        activity = .dialog
        if panel.runModal() == .OK, let url = panel.url, confirmReplacingSource() {
            importMedia(url)
        } else {
            activity = .idle
        }
    }

    @discardableResult
    func dropMedia(_ urls: [URL]) -> Bool {
        guard activity == .idle, !showingExportPreview, let url = urls.first, url.isFileURL,
              confirmReplacingSource() else { return false }
        importMedia(url)
        return true
    }

    private func confirmReplacingSource(buttonTitle: String = "更换素材") -> Bool {
        guard !queuedExports.isEmpty else { return true }
        let previousActivity = activity
        activity = .dialog
        defer { activity = previousActivity }
        let alert = NSAlert()
        alert.messageText = "还有 \(queuedExports.count) 段待导出"
        alert.informativeText = "更换素材会清空当前队列。"
        alert.addButton(withTitle: "继续编辑")
        alert.addButton(withTitle: buttonTitle)
        return alert.runModal() == .alertSecondButtonReturn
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
                liveCover = nil
                clip = newClip
                timeline = TimelineState(duration: newClip.duration, minimumSelection: newClip.gif == nil ? 0.02 : 0.01)
                ownedVideo = isRecording ? url : nil
                recentFile = nil
                exportNotice = nil
                queuedExports = []
                nextSegment = 1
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

    private var cropAlignment: Int { clip?.gif == nil ? 2 : 1 }

    func supportsCropRatio(_ ratio: CropRatio) -> Bool {
        guard let clip else { return false }
        return ratio == .free || ratio.pixelSize(fitting: clip.size, alignment: cropAlignment) != nil
    }

    func setCropRatio(_ ratio: CropRatio) {
        guard canEdit, let clip, supportsCropRatio(ratio) else { return }
        let bounds = CGRect(x: 0, y: 0, width: 1, height: 1)
        let selection = crop?.rect(in: bounds.size)
        if ratio == .free {
            setCrop(selection.map { VideoCrop(rect: $0) })
        } else {
            let candidate = VideoCrop(rect: selection ?? bounds, ratio: ratio)
            let fits = !candidate.pixelRect(in: clip.size, alignment: cropAlignment).isNull
            setCrop(fits ? candidate : VideoCrop(rect: bounds, ratio: ratio))
        }
    }

    func setCrop(_ value: VideoCrop?) {
        guard canEdit, let clip else { return }
        var selection = value
        if let value, value.ratio != .free {
            let region = value.pixelRect(in: clip.size, alignment: cropAlignment)
            guard !region.isNull else { return }
            selection = VideoCrop(rect: CGRect(x: region.minX / clip.size.width, y: region.minY / clip.size.height,
                                               width: region.width / clip.size.width, height: region.height / clip.size.height),
                                  ratio: value.ratio)
        }
        guard crop != selection else { return }
        pause()
        crop = selection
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

    func exportGIF() {
        if gifSizeMode.isWeChatPreset {
            previewGIF()
        } else {
            export(.gif)
        }
    }
    func exportVideo() { export(.video) }
    func exportLivePhoto() { export(.livePhoto) }

    func setLiveCover() {
        guard canSetLiveCover else { return }
        pause()
        liveCover = position
    }

    func clearLiveCover() {
        guard canExportVideo else { return }
        liveCover = nil
    }

    private var exportSelection: ExportSelection? {
        guard let range = timeline?.range else { return nil }
        return ExportSelection(range: range, crop: crop, live: liveOptions, gif: gifSelection)
    }

    func previewLivePhoto() {
        guard canExportVideo, let clip, let selection = exportSelection else { return }
        let name = title
        pause()
        runExport(.preparingLive, failureMessage: "实况预览失败。") { update in
            self.previewedLive = try await LivePhotoWriter.prepare(clip: clip, range: selection.range,
                options: selection.live, crop: selection.crop, name: name, progress: update)
        }
    }

    func saveLivePreview(_ live: LivePhotoWriter.Prepared) {
        guard activity == .idle, previewedLive === live,
              let folder = exportDestination(for: .livePhoto, name: title) else { return }
        previewedLive = nil
        recentFile = nil
        exportNotice = nil
        runExport(.exporting(.livePhoto), failureMessage: "实况保存失败。") { _ in
            self.recentFile = try await live.save(in: folder)
            self.exportNotice = .saved("已保存实况")
        }
    }

    func saveLiveToPhotos(_ preview: LivePhotoWriter.Prepared? = nil) {
        guard activity == .idle, let clip, clip.gif == nil, let selection = exportSelection,
              preview.map({ previewedLive === $0 }) ?? canExportVideo else { return }
        let name = title
        pause()
        previewedLive = nil
        recentFile = nil
        exportNotice = nil
        runExport(.savingToPhotos, failureMessage: "存入照片失败。") { update in
            let live: LivePhotoWriter.Prepared
            if let preview {
                live = preview
            } else {
                live = try await LivePhotoWriter.prepare(clip: clip, range: selection.range, options: selection.live,
                                                         crop: selection.crop, name: name) { await update($0 * 0.95) }
            }
            try await live.addToPhotos(progress: update)
            self.exportNotice = .photos
        }
    }

    func openPhotos() {
        guard let photos = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos"),
              NSWorkspace.shared.open(photos) else {
            problem = "请在 Mac 上打开「照片」查看刚存入的实况。"
            return
        }
    }

    func queueSelection() {
        guard canQueueSelection, let clip, let selection = exportSelection else { return }
        let formats = ExportFormat.allCases.filter { format in
            format == .gif ? selection.gif != nil : clip.gif == nil
        }
        guard let format = formats.first else { return }
        queuedExports.append(QueuedExport(name: "\(title)-片段 \(nextSegment)", format: format,
                                          formats: formats, selection: selection))
        nextSegment += 1
    }

    func exportQueued(liveToPhotos: Bool) {
        guard canEdit, !queuedExports.isEmpty else { return }
        let needsFolder = queuedExports.contains { $0.format != .livePhoto || !liveToPhotos }
        let folder = needsFolder ? chooseExportFolder(title: "选择批量导出的位置",
                                                      message: "每个片段会单独导出。") : nil
        guard !needsFolder || folder != nil else { return }
        exportQueued(to: folder, liveToPhotos: liveToPhotos)
    }

    func exportQueued(to folder: URL?, liveToPhotos: Bool = false) {
        guard canEdit, let clip, !queuedExports.isEmpty else { return }
        let jobs = queuedExports
        pause()
        recentFile = nil
        exportNotice = nil
        runExport(.exportingQueue, failureMessage: "批量导出失败。") { update in
            let files = FileManager.default
            let staging = folder?.appendingPathComponent(".kuangying-queue-\(UUID())", isDirectory: true)
            if let staging { try files.createDirectory(at: staging, withIntermediateDirectories: false) }
            defer { if let staging { try? files.removeItem(at: staging) } }

            var completed = 0
            var failures: [String] = []
            for (index, job) in jobs.enumerated() {
                try Task.checkCancellation()
                let jobProgress: ExportProgress = { value in
                    await update((Double(index) + value) / Double(jobs.count))
                }
                do {
                    if liveToPhotos && job.format == .livePhoto {
                        let live = try await LivePhotoWriter.prepare(clip: clip, range: job.range,
                            options: job.selection.live, crop: job.selection.crop, name: job.filename) {
                            await jobProgress($0 * 0.95)
                        }
                        try await live.addToPhotos(progress: jobProgress)
                    } else if let folder, let staging {
                        let ext = job.format.fileExtension
                        let target = ext.map { staging.appendingPathComponent(job.id.uuidString).appendingPathExtension($0) }
                            ?? staging
                        let result = try await self.writeExport(job.format, clip: clip, selection: job.selection,
                                                                name: job.filename, to: target, progress: jobProgress)
                        self.recentFile = try moveExportToAvailableName(
                            result, in: folder, basename: ext == nil ? result.lastPathComponent : job.filename,
                            fileExtension: ext)
                    } else {
                        throw MediaProblem(message: "请选择导出文件夹。")
                    }
                    self.queuedExports.removeAll { $0.id == job.id }
                    completed += 1
                    self.exportNotice = .saved("已导出 \(completed) 段")
                } catch {
                    try Task.checkCancellation()
                    failures.append("\(job.filename) · \(error.localizedDescription)")
                }
                await jobProgress(1)
            }
            if !failures.isEmpty {
                let details = failures.prefix(3).joined(separator: "\n")
                self.problem = "已导出 \(completed) 段，\(failures.count) 段仍在队列中。\n\(details)"
            }
        }
    }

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
        guard activity == .idle, previewedGIF === gif,
              let url = exportDestination(for: .gif, name: gif.url.deletingPathExtension().lastPathComponent) else { return }
        previewedGIF = nil
        exportNotice = nil
        runExport(.exporting(.gif), failureMessage: "GIF 保存失败。") { _ in
            try await gif.save(to: url, preserving: source)
            self.recentFile = url
            self.exportNotice = .saved("已保存 GIF")
        }
    }

    func exportVideoFromGIFPreview(_ gif: GIFWriter.Prepared) {
        guard activity == .idle, previewedGIF === gif, let clip, clip.gif == nil,
              let preparedGIF, preparedGIF.result === gif, preparedGIF.selection.clipID == clip.id else { return }
        let selection = preparedGIF.selection
        guard let url = exportDestination(for: .video, name: title) else { return }
        previewedGIF = nil
        recentFile = nil
        exportNotice = nil
        runExport(.exporting(.video), failureMessage: "MP4 导出失败。") { progress in
            try await VideoWriter.write(clip: clip, range: selection.range, crop: selection.crop,
                                       to: url, progress: progress)
            self.recentFile = url
            self.exportNotice = .saved("已保存 MP4")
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
        guard canEdit, let clip, let selection = exportSelection,
              format == .gif ? selection.gif != nil : clip.gif == nil else { return }
        let name = format == .gif ? gifTitle : title
        guard let url = exportDestination(for: format, name: name) else { return }
        recentFile = nil
        exportNotice = nil
        runExport(.exporting(format), failureMessage: "\(format.rawValue) 导出失败。") { update in
            self.recentFile = try await self.writeExport(format, clip: clip, selection: selection,
                                                        name: name, to: url, progress: update)
        }
    }

    private func writeExport(
        _ format: ExportFormat, clip: Clip, selection: ExportSelection,
        name: String, to url: URL, progress: @escaping ExportProgress
    ) async throws -> URL {
        switch format {
        case .gif:
            guard let selection = selection.gif else { throw MediaProblem(message: "请检查 GIF 导出设置。") }
            let gif = try await prepareGIF(clip: clip, selection: selection, progress: progress)
            try await gif.save(to: url, preserving: clip.url)
            return url
        case .video:
            try await VideoWriter.write(clip: clip, range: selection.range, crop: selection.crop, to: url, progress: progress)
            return url
        case .livePhoto:
            let live = try await LivePhotoWriter.prepare(clip: clip, range: selection.range, options: selection.live,
                                                         crop: selection.crop, name: name, progress: progress)
            return try await live.save(in: url)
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
                                                 crop: selection.crop, name: gifTitle, caption: selection.caption,
                                                 playback: selection.playback, progress: progress)
        try Task.checkCancellation()
        preparedGIF = (selection, result)
        return result
    }

    private func exportDestination(for format: ExportFormat, name: String) -> URL? {
        if format == .livePhoto {
            return chooseExportFolder(title: "选择 Live Photo 的保存位置", message: "将创建包含配对 JPG 和 MOV 的文件夹。")
        }
        let saver = NSSavePanel()
        saver.title = format == .gif ? "保存 GIF" : "保存剪辑视频"
        saver.allowedContentTypes = [format == .gif ? .gif : .mpeg4Movie]
        saver.nameFieldStringValue = exportFileStem(name) + (format == .gif ? ".gif" : "-剪辑.mp4")
        return runExportPanel(saver)
    }

    private func chooseExportFolder(title: String, message: String) -> URL? {
        let picker = NSOpenPanel()
        picker.title = title
        picker.prompt = "导出到这里"
        picker.message = message
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.allowedContentTypes = [.folder]
        return runExportPanel(picker)
    }

    private func runExportPanel(_ panel: NSSavePanel) -> URL? {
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
        guard activity == .idle, !showingExportPreview,
              !recording || confirmReplacingSource(buttonTitle: "开始录屏") else { return }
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
                    exportNotice = nil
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
                if recordingID != id { try? await newRecording.stop() }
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
