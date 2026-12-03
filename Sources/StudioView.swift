import AppKit
import AVKit
import SwiftUI

let selectionColor = Color(red: 0.36, green: 0.87, blue: 0.76)

private enum EditorAppearance: String {
    case system, light, dark

    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}

@main
struct KuangYingApp: App {
    @StateObject private var studio = Studio()
    @AppStorage("editorAppearance") private var appearance = EditorAppearance.system

    var body: some Scene {
        Window("框影 GIF", id: "studio") {
            StudioView(studio: studio)
                .frame(minWidth: 800, minHeight: 630)
                .containerBackground(.clear, for: .window)
                .preferredColorScheme(appearance.colorScheme)
        }
        .defaultSize(width: 990, height: 720)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("打开视频或 GIF…", action: studio.openMedia)
                    .keyboardShortcut("o", modifiers: .command)
                    .disabled(studio.activity != .idle)
                Button("框选截图", action: studio.captureScreenshot)
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(studio.activity != .idle)
                Button(studio.activity == .recording ? "停止录制" : "框选录屏", action: studio.recordOrStop)
                    .keyboardShortcut("r", modifiers: [.command, .shift])
                    .disabled(studio.activity != .idle && studio.activity != .recording)
                Divider()
                Button("导出 GIF…", action: studio.exportGIF)
                    .keyboardShortcut("e", modifiers: .command)
                    .disabled(!studio.canExportGIF)
                Button("导出视频（MP4）…", action: studio.exportVideo)
                    .keyboardShortcut("e", modifiers: [.command, .shift])
                    .disabled(!studio.canExportVideo)
                Button("预览并导出 Live Photo…", action: studio.previewLivePhoto)
                    .keyboardShortcut("e", modifiers: [.option, .command])
                    .disabled(!studio.canExportVideo)
                Button("将 Live Photo 存入照片") { studio.saveLiveToPhotos() }
                    .disabled(!studio.canExportVideo)
            }
            CommandMenu("时间轴") {
                Button("放大") { studio.zoom(by: 1.6) }
                    .keyboardShortcut(.upArrow, modifiers: .command)
                    .disabled(!studio.canEdit || studio.timeline?.canZoomIn != true)
                Button("缩小") { studio.zoom(by: 1 / 1.6) }
                    .keyboardShortcut(.downArrow, modifiers: .command)
                    .disabled(!studio.canEdit || studio.timeline?.canZoomOut != true)
                Button("显示完整时间轴", action: studio.resetZoom)
                    .keyboardShortcut("0", modifiers: .command)
                    .disabled(!studio.canEdit || studio.timeline?.canZoomOut != true)
                Divider()
                Button("播放或暂停选段", action: studio.togglePlayback)
                    .keyboardShortcut(.space, modifiers: [])
                    .disabled(!studio.canEdit || studio.editingText)
                Toggle("循环播放选段", isOn: $studio.loopSelection)
                    .disabled(!studio.canEdit)
                Button("上一帧") { studio.stepFrame(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: [])
                    .disabled(!studio.canEdit || studio.editingText)
                Button("下一帧") { studio.stepFrame(1) }
                    .keyboardShortcut(.rightArrow, modifiers: [])
                    .disabled(!studio.canEdit || studio.editingText)
                Button("以播放头设置入点") { studio.setLower(studio.position) }
                    .keyboardShortcut("i", modifiers: [])
                    .disabled(!studio.canEdit || studio.editingText)
                Button("以播放头设置出点") { studio.setUpper(studio.position) }
                    .keyboardShortcut("o", modifiers: [])
                    .disabled(!studio.canEdit || studio.editingText)
            }
            CommandMenu("外观") {
                Picker("应用外观", selection: $appearance) {
                    Text("跟随系统").tag(EditorAppearance.system)
                    Text("浅色").tag(EditorAppearance.light)
                    Text("深色").tag(EditorAppearance.dark)
                }
                .pickerStyle(.inline)
            }
        }
    }
}

struct StudioView: View {
    private enum EditingField: Hashable { case limit, caption, queueName(UUID) }

    @ObservedObject var studio: Studio
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @State private var dropTarget = false
    @State private var isCropping = false
    @State private var isEditingCaption = false
    @State private var showExportQueue = false
    @State private var queueLiveToPhotos = false
    @FocusState private var editingField: EditingField?

    private var motion: Animation? { reduceMotion ? nil : .smooth(duration: 0.26) }

    var body: some View {
        VStack(spacing: 0) {
            captureBar
            VStack(spacing: 0) {
                preview
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .overlay {
                        RoundedRectangle(cornerRadius: 16)
                            .strokeBorder(dropTarget ? selectionColor : .white.opacity(0.12),
                                          lineWidth: dropTarget ? 2 : 1)
                            .animation(motion, value: dropTarget)
                            .allowsHitTesting(false)
                    }
                    .dropDestination(for: URL.self) { urls, _ in studio.dropMedia(urls) } isTargeted: {
                        dropTarget = $0
                    }
                    .padding(.horizontal, 18)
                if let clip = studio.clip, let timeline = studio.timeline {
                    editor(clip: clip, timeline: timeline)
                        .transition(.opacity.combined(with: .offset(y: 8)))
                } else {
                    HStack {
                        Text("GIF、MP4、MOV 及 macOS 可播放的视频")
                        Spacer()
                        Text("⌘⇧S  截图    ⌘⇧R  录屏").monospacedDigit()
                    }
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 20)
                    .padding(.vertical, 14)
                    .transition(.opacity)
                }
            }
            .background(Color(nsColor: .windowBackgroundColor))
        }
        .animation(motion, value: studio.clip?.id)
        .background(WindowReference { studio.window = $0 })
        .onChange(of: studio.clip?.id) {
            endEditing()
            showExportQueue = false
            queueLiveToPhotos = false
        }
        .onChange(of: editingField) { studio.editingText = editingField != nil }
        .onExitCommand { endEditing() }
        .sheet(item: $studio.previewedGIF) { gif in
            GIFPreviewSheet(gif: gif, save: { studio.saveGIFPreview(gif) },
                            saveVideo: studio.clip?.gif == nil ? { studio.exportVideoFromGIFPreview(gif) } : nil)
        }
        .sheet(item: $studio.previewedLive) { live in
            LivePhotoPreviewSheet(live: live, save: { studio.saveLivePreview(live) },
                                  saveToPhotos: { studio.saveLiveToPhotos(live) })
        }
        .alert("框影 GIF", isPresented: Binding(
            get: { studio.problem != nil },
            set: { if !$0 { studio.problem = nil } }
        )) {
            Button("确定", role: .cancel) { studio.problem = nil }
        } message: {
            Text(studio.problem ?? "")
        }
    }

    private func endEditing() {
        isCropping = false
        isEditingCaption = false
        editingField = nil
    }

    private var captureBar: some View {
        let background = Color(nsColor: .windowBackgroundColor)
        return VStack(spacing: 0) {
            background.frame(height: 9)
            HStack(spacing: 0) {
                background.frame(width: 18)
                HStack(spacing: 2) {
                    Button(action: studio.openMedia) {
                        Label("打开素材", systemImage: "folder")
                    }
                    .help("打开视频或 GIF（⌘O）")
                    Button(action: studio.captureScreenshot) {
                        Label("框选截图", systemImage: "viewfinder")
                    }
                    .help("框选并保存 PNG（⌘⇧S）")
                    Button(action: studio.recordOrStop) {
                        Label("框选录屏", systemImage: "record.circle")
                    }
                    .help("框选区域录制 GIF 素材（⌘⇧R）")
                }
                .disabled(studio.activity != .idle)
                .modifier(ToolbarGlass())
                background.frame(minWidth: 12, maxWidth: .infinity)
                if studio.clip != nil || studio.recentFile != nil || studio.recoveredRecording != nil {
                    editActions.modifier(ToolbarGlass())
                }
                background.frame(width: 18)
            }
            .buttonStyle(ToolbarButtonStyle())
            .frame(height: ToolbarGlass.height)
            background.frame(height: 9)
        }
        .animation(motion, value: studio.crop != nil)
        .animation(motion, value: studio.recentFile)
    }

    private var editActions: some View {
        HStack(spacing: 2) {
            if studio.clip != nil {
                if studio.crop != nil {
                    Button("清除裁剪") { studio.setCrop(nil) }
                        .disabled(!studio.canEdit)
                        .transition(.opacity.combined(with: .offset(x: 6)))
                }
                Button {
                    if !isCropping && studio.playing { studio.togglePlayback() }
                    isEditingCaption = false
                    editingField = nil
                    isCropping.toggle()
                } label: {
                    Label {
                        Text(isCropping ? "完成裁剪" : "裁剪画面")
                            .contentTransition(.opacity)
                    } icon: {
                        Image(systemName: isCropping ? "checkmark" : "crop")
                            .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                    }
                }
                .animation(motion, value: isCropping)
                .disabled(!studio.canEdit)
                .help("框选导出时要保留的画面")
                Button {
                    if !isEditingCaption && studio.playing { studio.togglePlayback() }
                    isCropping = false
                    isEditingCaption.toggle()
                    editingField = isEditingCaption ? .caption : nil
                } label: {
                    Label(isEditingCaption ? "完成" : "加字", systemImage: isEditingCaption ? "checkmark" : "textformat")
                }
                .disabled(!studio.canEdit)
                .help("给导出的 GIF 加字")
            }
            if let url = studio.recentFile {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Label("在访达中显示", systemImage: "checkmark.circle.fill")
                }
                .help(url.lastPathComponent)
                .transition(.opacity.combined(with: .scale(scale: 0.94, anchor: .trailing)))
            }
            if let notice = studio.exportNotice {
                if notice == .photos {
                    Button(action: studio.openPhotos) {
                        Label("打开照片", systemImage: "photo.on.rectangle")
                    }
                    .help("已存入照片。在「照片」中选中实况后，可通过分享菜单隔空投送到 iPhone")
                }
                Label(notice.text, systemImage: "checkmark.circle")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            if let url = studio.recoveredRecording {
                Button {
                    NSWorkspace.shared.activateFileViewerSelecting([url])
                } label: {
                    Label("录屏素材", systemImage: "film")
                }
                .help("在访达中查看录屏原文件")
            }
        }
    }

    private var preview: some View {
        ZStack {
            Color(red: 0.052, green: 0.064, blue: 0.078)
            if let clip = studio.clip {
                if let gif = clip.gif {
                    GeometryReader { geometry in
                        let frame = AVMakeRect(aspectRatio: clip.size,
                                               insideRect: CGRect(origin: .zero, size: geometry.size))
                        AnimatedGIFPreview(gif: gif, index: gif.index(at: studio.position))
                            .id(clip.id)
                            .frame(width: frame.width, height: frame.height)
                            .position(x: frame.midX, y: frame.midY)
                    }
                } else {
                    VideoPreview(player: studio.player)
                }
                if isCropping || studio.crop != nil {
                    GeometryReader { geometry in
                        let frame = AVMakeRect(aspectRatio: clip.size,
                                               insideRect: CGRect(origin: .zero, size: geometry.size))
                        VideoCropOverlay(crop: studio.crop, editing: isCropping && studio.canEdit) {
                            studio.setCrop($0)
                        }
                            .frame(width: frame.width, height: frame.height)
                            .position(x: frame.midX, y: frame.midY)
                    }
                    .allowsHitTesting(isCropping && studio.canEdit)
                    .transition(.opacity)
                }
                if let caption = studio.activeCaption {
                    captionOverlay(caption, clip: clip)
                        .allowsHitTesting(isEditingCaption && studio.canEdit)
                }
            } else {
                VStack(spacing: 11) {
                    Image(systemName: "film")
                        .font(.system(size: 31, weight: .light))
                        .foregroundStyle(selectionColor)
                        .accessibilityHidden(true)
                    Text("拖入视频或 GIF")
                        .font(.system(size: 21, weight: .semibold))
                }
                .foregroundStyle(.white)
                .disabled(studio.activity != .idle)
                .transition(.opacity)
            }
            if studio.activity == .loading {
                ProgressView("读取素材…")
                    .padding(18)
                    .foregroundStyle(.white)
                    .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 10))
                    .transition(.opacity.combined(with: .scale(scale: 0.96)))
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 16))
        .animation(motion, value: studio.activity == .loading)
        .overlay(alignment: .bottom) {
            if let clip = studio.clip {
                GeometryReader { geometry in
                    let bounds = CGRect(origin: .zero, size: geometry.size)
                    let video = AVMakeRect(aspectRatio: clip.size, insideRect: bounds)
                    let centerX = isEditingCaption ? bounds.maxX - 108 : bounds.midX
                    let glass = CGRect(x: centerX - 96, y: max(bounds.minY, video.maxY - 50),
                                       width: 192, height: 35)
                    ZStack {
                        if !reduceTransparency && clip.gif == nil {
                            VideoGlassBackdrop(player: studio.player, clip: clip, visibleVideo: video,
                                               glassRect: glass, crop: studio.crop)
                        }
                        playbackHUD(duration: clip.duration)
                    }
                    .frame(width: glass.width, height: glass.height)
                    .position(x: glass.midX, y: glass.midY)
                }
                .transition(.opacity.combined(with: .offset(y: 6)))
            }
        }
        .animation(motion, value: isCropping)
    }

    private func captionOverlay(_ caption: GIFCaption, clip: Clip) -> some View {
        GeometryReader { geometry in
            let video = AVMakeRect(aspectRatio: clip.size, insideRect: CGRect(origin: .zero, size: geometry.size))
            let relative = studio.crop?.rect(in: video.size) ?? CGRect(origin: .zero, size: video.size)
            let frame = relative.offsetBy(dx: video.minX, dy: video.minY)
            Canvas { context, size in
                context.withCGContext { cg in
                    cg.translateBy(x: 0, y: size.height)
                    cg.scaleBy(x: 1, y: -1)
                    caption.layout(in: size)?.draw(in: cg)
                }
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 2)
                .onChanged { drag in
                    guard frame.width > 0, frame.height > 0 else { return }
                    studio.caption.x = min(1, max(0, drag.location.x / frame.width))
                    studio.caption.y = min(1, max(0, drag.location.y / frame.height))
                    editingField = nil
                })
            .frame(width: frame.width, height: frame.height)
            .position(x: frame.midX, y: frame.midY)
            .accessibilityHidden(true)
        }
    }

    private func playbackHUD(duration: Double) -> some View {
        Button(action: studio.togglePlayback) {
            HStack(spacing: 9) {
                Image(systemName: studio.playing ? "pause.fill" : "play.fill")
                    .frame(width: 17)
                    .contentTransition(reduceMotion ? .identity : .symbolEffect(.replace))
                Text(timeLabel(studio.position)).fontWeight(.semibold)
                Text("/ " + timeLabel(duration)).foregroundStyle(.white.opacity(0.78))
            }
            .font(.callout.monospacedDigit())
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .modifier(EditorGlassSurface(shape: Capsule(), overVideo: true))
        .animation(motion, value: studio.playing)
        .accessibilityLabel(studio.playing ? "暂停" : "播放选段")
        .accessibilityValue("\(timeLabel(studio.position)) / \(timeLabel(duration))")
        .help("播放或暂停选段（空格）")
        .disabled(!studio.canEdit)
    }

    private func editor(clip: Clip, timeline: TimelineState) -> some View {
        VStack(spacing: 10) {
            HStack(spacing: 10) {
                Text(studio.title)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(outputDimensions(clip))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer()
                exportQueueButtons
                Divider().frame(height: 14)
                gifPlaybackMenu
                Divider().frame(height: 14)
                Toggle("循环播放选段", systemImage: "repeat", isOn: $studio.loopSelection)
                    .labelStyle(.iconOnly)
                    .toggleStyle(.button)
                    .help("循环播放选段")
                Divider().frame(height: 14)
                zoomButtons(timeline: timeline)
            }
            .disabled(!studio.canEdit)
            if isCropping {
                cropControls
            }
            TimelineView(clip: clip, timeline: timeline, studio: studio)
                .disabled(!studio.canEdit)
            if isEditingCaption {
                captionControls
            }
            HStack(spacing: 12) {
                HStack(spacing: 6) {
                    Text("选段").foregroundStyle(.secondary)
                    Text("\(timeLabel(timeline.lower))  –  \(timeLabel(timeline.upper))")
                        .fontWeight(.medium)
                    Text("· \(timeLabel(timeline.upper - timeline.lower))")
                        .foregroundStyle(.secondary)
                }
                .font(.callout.monospacedDigit())
                Spacer()
                Picker("GIF 导出方式", selection: $studio.gifSizeMode) {
                    ForEach(Studio.GIFSizeMode.allCases, id: \.self) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .labelsHidden()
                .pickerStyle(.menu)
                .accessibilityLabel("GIF 导出方式")
                .help(studio.gifSizeMode.help)
                switch studio.gifSizeMode {
                case .manual:
                    manualGIFControls(importedGIF: clip.gif != nil)
                case .weChatChat, .weChatSticker:
                    EmptyView()
                case .custom:
                    if studio.gifSettings == nil {
                        Text("请输入正整数")
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                    HStack(spacing: 5) {
                        TextField("上限", text: $studio.gifLimitKB)
                            .labelsHidden()
                            .frame(width: 66)
                            .multilineTextAlignment(.trailing)
                            .monospacedDigit()
                            .accessibilityLabel("GIF 大小上限（KB）")
                            .focused($editingField, equals: .limit)
                            .onSubmit { editingField = nil }
                        Text("KB").foregroundStyle(.secondary)
                    }
                }
            }
            .controlSize(.regular)
            .disabled(!studio.canEdit)
            HStack(spacing: 10) {
                HStack(spacing: 12) {
                    Text(studio.currentGIF == nil ? "预计大小" : "大小")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    if let gif = studio.currentGIF {
                        HStack(spacing: 4) {
                            Text("GIF").foregroundStyle(.secondary)
                            Text(gifSizeLabel(gif.bytes)).fontWeight(.medium).monospacedDigit()
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel("GIF 实际大小")
                        .accessibilityValue(gifSizeLabel(gif.bytes))
                        .help("GIF 实际大小")
                    } else if case let .manual(fps, width, compression) = studio.gifSettings {
                        ExportSizeEstimate(studio: studio, clip: clip, range: timeline.range, crop: studio.crop,
                                           format: .gif(fps: fps, width: width, compression: compression,
                                                        caption: studio.activeCaption, playback: studio.gifOutputPlayback),
                                           active: studio.canEdit)
                    } else {
                        Text("GIF 待试压")
                            .foregroundStyle(.secondary)
                            .help("预览或导出后显示 GIF 的实际大小")
                    }
                    if clip.gif == nil {
                        ExportSizeEstimate(studio: studio, clip: clip, range: timeline.range, crop: studio.crop,
                                           format: .video, active: studio.canEdit)
                        ExportSizeEstimate(studio: studio, clip: clip, range: timeline.range, crop: studio.crop,
                                           format: .live(studio.liveOptions),
                                           active: studio.canEdit && (!studio.playing || studio.liveCover != nil))
                    }
                }
                .font(.callout)
                .lineLimit(1)
                Spacer()
                if let message = exportProgressLabel {
                    Text(message)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    ProgressView(value: studio.progress)
                        .frame(width: 102)
                        .accessibilityLabel("导出进度")
                        .animation(reduceMotion ? nil : .linear(duration: 0.12), value: studio.progress)
                    Button("取消", action: studio.cancelExport)
                } else {
                    if clip.gif == nil {
                        Button(action: studio.exportVideo) {
                            Label("导出视频", systemImage: "film")
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .help("导出选段为 MP4（⌘⇧E）")
                        .disabled(!studio.canEdit)
                        liveExportMenu
                    }
                    if !studio.gifSizeMode.isWeChatPreset {
                        Button(action: studio.previewGIF) {
                            Label("预览 GIF", systemImage: "play.rectangle")
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                        .help("预览实际生成的 GIF，可以复制或拖出文件")
                        .disabled(!studio.canExportGIF)
                    }
                    Button(action: studio.exportGIF) {
                        Label(studio.gifSizeMode.isWeChatPreset ? "生成 GIF" : "导出 GIF",
                              systemImage: "square.and.arrow.down")
                    }
                    .modifier(ExportButtonStyle())
                    .help(studio.gifSizeMode.isWeChatPreset ? "先看 GIF 成品和实际大小，再复制或保存（⌘E）" : "导出选段为 GIF（⌘E）")
                    .disabled(!studio.canExportGIF)
                }
            }
            .controlSize(.regular)
            .animation(motion, value: studio.activity)
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 16)
    }

    private var liveExportMenu: some View {
        Menu {
            Button("设为封面", action: studio.setLiveCover)
                .disabled(!studio.canSetLiveCover)
                .help("把播放头停在选段内，用当前画面作为实况封面")
            if let time = studio.liveCover {
                Button("清除封面（\(timeLabel(time))）", action: studio.clearLiveCover)
            }
            Picker("实况声音", selection: $studio.liveIncludesSound) {
                Text("保留原声").tag(true)
                Text("静音").tag(false)
            }
            .pickerStyle(.inline)
            Divider()
            Button("保存 JPG 和 MOV…", action: studio.exportLivePhoto)
            Button("存入照片") { studio.saveLiveToPhotos() }
        } label: {
            Label("导出 Live", systemImage: studio.liveCover == nil ? "livephoto" : "lock")
        } primaryAction: {
            studio.previewLivePhoto()
        }
        .menuStyle(.borderedButton)
        .buttonBorderShape(.capsule)
        .help(studio.liveCover.map { "已选封面 \(timeLabel($0))。点击预览实况，打开菜单可更换封面或设置声音。" }
              ?? "点击预览实况，打开菜单可指定封面或设置声音")
        .disabled(!studio.canExportVideo)
    }

    private var exportQueueButtons: some View {
        HStack(spacing: 5) {
            Button(action: studio.queueSelection) {
                Label("加入队列", systemImage: "plus")
            }
            .help("保留当前选段和导出设置，继续挑选下一段")
            .disabled(!studio.canQueueSelection)
            Button { showExportQueue.toggle() } label: {
                Label("待导出 \(studio.queuedExports.count)", systemImage: "list.bullet")
                    .monospacedDigit()
            }
            .help("给片段命名、选择格式并批量导出")
            .popover(isPresented: $showExportQueue, arrowEdge: .bottom) {
                exportQueuePanel
            }
        }
        .fixedSize()
        .controlSize(.small)
        .buttonStyle(.bordered)
        .onChange(of: showExportQueue) {
            if !showExportQueue, case .queueName = editingField { editingField = nil }
        }
    }

    private var exportQueuePanel: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("待导出片段").font(.headline)
            if studio.queuedExports.isEmpty {
                Text("选好时间范围后，点「加入队列」。")
                    .foregroundStyle(.secondary)
            } else {
                ScrollView {
                    VStack(spacing: 8) {
                        ForEach($studio.queuedExports) { $job in
                            HStack(spacing: 8) {
                                VStack(alignment: .leading, spacing: 4) {
                                    TextField("片段名称", text: $job.name)
                                        .textFieldStyle(.roundedBorder)
                                        .focused($editingField, equals: .queueName(job.id))
                                    Text("\(timeLabel(job.range.lowerBound)) – \(timeLabel(job.range.upperBound))")
                                        .font(.caption.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                }
                                Picker("导出格式", selection: $job.format) {
                                    ForEach(job.formats, id: \.self) { format in
                                        Text(format.label).tag(format)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(width: 112)
                                Button {
                                    let id = job.id
                                    if editingField == .queueName(id) { editingField = nil }
                                    studio.queuedExports.removeAll { $0.id == id }
                                } label: {
                                    Image(systemName: "minus.circle").foregroundStyle(.secondary)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("移除\(job.name)")
                                .help("从队列移除此片段")
                            }
                        }
                    }
                    .padding(.trailing, 2)
                }
                .frame(height: min(264, CGFloat(studio.queuedExports.count) * 50 - 2))
                HStack {
                    if studio.queuedExports.contains(where: { $0.format == .livePhoto }) {
                        Toggle("实况存入照片", isOn: $queueLiveToPhotos)
                            .help("将队列里的 Live Photo 添加到「照片」")
                    }
                    Spacer()
                    Button(queueLiveToPhotos && studio.queuedExports.allSatisfy({ $0.format == .livePhoto })
                           ? "全部存入照片" : "全部导出…") {
                        let toPhotos = queueLiveToPhotos
                        showExportQueue = false
                        studio.exportQueued(liveToPhotos: toPhotos)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .frame(width: 422)
        .padding(16)
        .controlSize(.regular)
    }

    private var gifPlaybackMenu: some View {
        Menu {
            Picker("播放顺序", selection: $studio.gifOutputPlayback.direction) {
                ForEach(GIFPlayback.Direction.allCases, id: \.self) { direction in
                    Text(direction.rawValue).tag(direction)
                }
            }
            Divider()
            Picker("播放速度", selection: $studio.gifOutputPlayback.speed) {
                ForEach(GIFPlayback.Speed.allCases, id: \.self) { speed in
                    Text(speed.label).tag(speed)
                }
            }
        } label: {
            let playback = studio.gifOutputPlayback
            Label("GIF \(playback.speed.label) · \(playback.direction.rawValue)", systemImage: "speedometer")
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .help("调整导出 GIF 的播放顺序和速度")
    }

    private var cropControls: some View {
        HStack(spacing: 8) {
            Text("裁剪比例").foregroundStyle(.secondary)
            Picker("裁剪比例", selection: Binding(
                get: { studio.crop?.ratio ?? .free }, set: studio.setCropRatio
            )) {
                ForEach(CropRatio.allCases, id: \.self) { ratio in
                    Text(ratio.rawValue).tag(ratio)
                        .disabled(!studio.supportsCropRatio(ratio))
                }
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            .fixedSize()
            Spacer()
        }
        .font(.callout)
        .disabled(!studio.canEdit)
    }

    private var captionControls: some View {
        HStack(spacing: 10) {
            TextField("GIF 文字", text: $studio.caption.text)
                .accessibilityLabel("GIF 文字")
                .focused($editingField, equals: .caption)
                .onSubmit { editingField = nil }
            Text("字号")
            Slider(value: $studio.caption.size, in: 0.05...0.25, step: 0.01)
                .frame(width: 86)
                .accessibilityLabel("文字字号")
            Text("描边")
            Slider(value: $studio.caption.outline, in: 0...0.18, step: 0.01)
                .frame(width: 86)
                .accessibilityLabel("文字描边")
            Text("拖动画面里的文字")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .disabled(!studio.canEdit)
    }

    private func manualGIFControls(importedGIF: Bool) -> some View {
        Group {
            Picker("帧率", selection: importedGIF ? $studio.importedGIFFPS : $studio.fps) {
                if importedGIF { Text("原帧率").tag(0) }
                Text("10 fps").tag(10)
                Text("15 fps").tag(15)
                Text("24 fps").tag(24)
                Text("30 fps").tag(30)
            }
            .labelsHidden().frame(width: 82)
            .pickerStyle(.menu)
            .accessibilityLabel("GIF 帧率")
            Picker("宽度", selection: importedGIF ? $studio.importedGIFWidth : $studio.maximumWidth) {
                Text("480 px").tag(480)
                Text("720 px").tag(720)
                Text("1080 px").tag(1080)
                Text("原始宽度").tag(0)
            }
            .labelsHidden().frame(width: 98)
            .pickerStyle(.menu)
            .accessibilityLabel("GIF 最大宽度")
            Picker("压缩", selection: $studio.compression) {
                ForEach(GIFCompression.allCases, id: \.self) { mode in
                    Text(mode.rawValue).tag(mode)
                }
            }
            .labelsHidden().frame(width: 108)
            .pickerStyle(.menu)
            .accessibilityLabel("GIF 压缩方式")
            .help(studio.compression.help)
        }
    }

    private var exportProgressLabel: String? {
        switch studio.activity {
        case .preparingGIF: "正在生成 GIF…"
        case .preparingLive: "正在生成实况…"
        case .savingToPhotos: "正在存入照片…"
        case .exportingQueue: "正在批量导出…"
        case .exporting(let format): "正在导出\(format.rawValue)…"
        default: nil
        }
    }

    private func outputDimensions(_ clip: Clip) -> String {
        func dimensions(_ size: CGSize) -> String { "\(Int(size.width.rounded())) × \(Int(size.height.rounded()))" }

        var gif = studio.currentGIF?.size
        if gif == nil && studio.gifSizeMode == .manual {
            gif = GIFWriter.outputSize(clip: clip, maximumWidth: studio.gifMaximumWidth, crop: studio.crop)
        }
        let other: String
        if let crop = studio.crop, clip.gif == nil {
            other = VideoWriter.croppedRegion(crop, in: clip.size).map { "视频 / Live \(dimensions($0.size))" }
                ?? "视频 / Live 选区过小"
        } else {
            other = "原片 \(dimensions(clip.size))"
        }
        return gif.map { "GIF \(dimensions($0)) · \(other)" } ?? other
    }

    private func zoomButtons(timeline: TimelineState) -> some View {
        let percent = Int((timeline.duration / timeline.span * 100).rounded())
        return HStack(spacing: 4) {
            Button { studio.zoom(by: 1 / 1.6) } label: {
                Image(systemName: "minus.magnifyingglass")
            }
            .accessibilityLabel("缩小时间轴").help("缩小时间轴（⌘↓）")
            .disabled(!timeline.canZoomOut)
            Button(action: studio.resetZoom) {
                Text("\(percent)%").monospacedDigit()
                    .frame(minWidth: 46)
                    .contentTransition(reduceMotion ? .identity : .numericText(value: Double(percent)))
                    .animation(motion, value: percent)
            }
            .accessibilityLabel("显示完整时间轴").help("显示完整时间轴（⌘0）")
            Button { studio.zoom(by: 1.6) } label: {
                Image(systemName: "plus.magnifyingglass")
            }
            .accessibilityLabel("放大时间轴").help("放大时间轴（⌘↑）")
            .disabled(!timeline.canZoomIn)
        }
        .buttonStyle(.borderless)
    }
}

private struct EditorGlassSurface<Surface: InsettableShape>: ViewModifier {
    let shape: Surface
    var overVideo = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        surface(content)
            .overlay {
                shape.strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(overVideo || colorScheme == .dark ? 0.34 : 0.84),
                                 .white.opacity(0.08),
                                 .primary.opacity(colorScheme == .dark ? 0.16 : 0.13)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ),
                    lineWidth: 1
                )
                .allowsHitTesting(false)
            }
    }

    @ViewBuilder
    private func surface(_ content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.glassEffect(.clear.tint(overVideo ? .black.opacity(0.19) : nil)
                .interactive(overVideo), in: shape)
        } else {
            content
                .background(.regularMaterial, in: shape)
                .background(.black.opacity(overVideo ? 0.55 : 0), in: shape)
        }
    }
}

private struct ToolbarButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        ButtonBody(configuration: configuration)
    }

    private struct ButtonBody: View {
        let configuration: Configuration
        @Environment(\.isEnabled) private var isEnabled
        @Environment(\.accessibilityReduceMotion) private var reduceMotion
        @State private var hovering = false

        var body: some View {
            let pressed = isEnabled && configuration.isPressed
            let highlighted = isEnabled && (hovering || pressed)

            configuration.label
                .foregroundStyle(Color.primary.opacity(isEnabled ? 0.9 : 0.43))
                .padding(.horizontal, 9)
                .frame(height: 28)
                .background {
                    Capsule()
                        .fill(.primary.opacity(pressed ? 0.18 : 0.1))
                        .opacity(highlighted ? 1 : 0)
                        .scaleEffect(highlighted || reduceMotion ? 1 : 0.9)
                }
                .scaleEffect(pressed && !reduceMotion ? 0.96 : 1)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(reduceMotion ? nil : .easeOut(duration: 0.17), value: highlighted)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.12), value: pressed)
        }
    }
}

private struct ToolbarGlass: ViewModifier {
    static let height: CGFloat = 38

    func body(content: Content) -> some View {
        let background = Color(nsColor: .windowBackgroundColor)
        return content
            .padding(.horizontal, 5)
            .frame(height: Self.height)
            .fixedSize(horizontal: true, vertical: false)
            .modifier(EditorGlassSurface(shape: Capsule()))
            .background {
                ZStack {
                    DesktopBackdrop(height: Self.height)
                    Capsule().fill(background.opacity(0.2))
                    Canvas { context, size in
                        let bounds = CGRect(origin: .zero, size: size)
                        var corners = Path(bounds)
                        corners.addPath(Capsule().path(in: bounds))
                        context.fill(corners, with: .color(background), style: FillStyle(eoFill: true))
                    }
                }
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
    }
}

private struct DesktopBackdrop: NSViewRepresentable {
    let height: CGFloat

    func makeNSView(context: Context) -> NSVisualEffectView {
        let mask = NSImage(size: NSSize(width: height, height: height), flipped: false) { rect in
            NSColor.white.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
        let cap = height / 2 - 1
        mask.capInsets = NSEdgeInsets(top: cap, left: cap, bottom: cap, right: cap)
        mask.resizingMode = .stretch

        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .active
        view.maskImage = mask
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

private struct ExportButtonStyle: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.buttonStyle(.glassProminent).buttonBorderShape(.capsule)
        } else {
            content.buttonStyle(.borderedProminent)
        }
    }
}

private struct VideoCropOverlay: View {
    let crop: VideoCrop?
    let editing: Bool
    let commit: (VideoCrop) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @GestureState private var drag: CGRect?

    var body: some View {
        GeometryReader { geometry in
            let bounds = CGRect(origin: .zero, size: geometry.size)
            let existing = crop?.rect(in: geometry.size)
            let ratio = crop?.ratio ?? .free
            let selection = drag ?? existing
            ZStack(alignment: .top) {
                Canvas { context, _ in
                    guard let selection else { return }
                    var shade = Path(bounds)
                    shade.addRect(selection)
                    context.fill(shade, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
                    context.stroke(Path(selection.insetBy(dx: 0.75, dy: 0.75)),
                                   with: .color(selectionColor), lineWidth: 1.5)
                    if editing {
                        let diameter = min(6, min(selection.width, selection.height) / 3)
                        for point in VideoCropDrag.corners(of: selection) {
                            let dot = CGRect(x: point.x - diameter / 2, y: point.y - diameter / 2,
                                             width: diameter, height: diameter)
                            context.fill(Path(ellipseIn: dot), with: .color(selectionColor))
                        }
                    }
                }
                if editing {
                    Text(crop == nil ? "拖动框选要保留的画面" : "拖动框内移动  ·  拖动四角调整大小")
                        .font(.callout.weight(.semibold))
                        .padding(.horizontal, 11)
                        .padding(.vertical, 7)
                        .foregroundStyle(.white)
                        .background(.black.opacity(0.73), in: Capsule())
                        .padding(.top, 10)
                        .allowsHitTesting(false)
                        .transition(.opacity.combined(with: .offset(y: -5)))
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.19), value: editing)
            .frame(width: bounds.width, height: bounds.height)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 3)
                .updating($drag) { event, current, _ in
                    current = VideoCropDrag.selection(from: event.startLocation, to: event.location,
                                                      existing: existing, in: bounds, aspect: ratio.aspect)
                }
                .onEnded { event in
                    guard let rect = VideoCropDrag.selection(from: event.startLocation, to: event.location,
                                                            existing: existing, in: bounds, aspect: ratio.aspect) else { return }
                    commit(VideoCrop(rect: CGRect(x: rect.minX / bounds.width, y: rect.minY / bounds.height,
                                                  width: rect.width / bounds.width, height: rect.height / bounds.height),
                                     ratio: ratio))
                })
            .accessibilityLabel("视频画面裁剪")
        }
    }
}

private struct ExportSizeEstimate: View {
    enum Format: Hashable {
        case gif(fps: Int, width: Int, compression: GIFCompression, caption: GIFCaption?, playback: GIFPlayback)
        case video
        case live(LivePhotoWriter.Options)

        var name: String {
            switch self {
            case .gif: "GIF"
            case .video: "视频"
            case .live: "Live"
            }
        }

        var help: String {
            switch self {
            case .gif: "按当前 GIF 设置试编码。长选段按连续画面分段试算。"
            case .video: "按实际 MP4 设置试编码。超过 12 秒时对选段抽样。"
            case .live: "包含封面 JPG 和动态 MOV。按选择的封面与声音设置估算。"
            }
        }

        var delay: Duration {
            switch self {
            case .gif: .milliseconds(300)
            case .video: .milliseconds(400)
            case .live: .milliseconds(550)
            }
        }
    }

    let studio: Studio
    let clip: Clip
    let range: ClosedRange<Double>
    let crop: VideoCrop?
    let format: Format
    let active: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private struct Request: Hashable {
        let clipID: UUID
        let range: ClosedRange<Double>
        let crop: VideoCrop?
        let format: Format
    }
    @State private var result: (request: Request, bytes: Int?)?

    var body: some View {
        let request = Request(clipID: clip.id, range: range, crop: crop, format: format)
        let current = result?.request == request
        let updating = active && !current
        let previous = result?.request
        let matchingSelection = previous?.clipID == clip.id && previous?.range == range && previous?.crop == crop
        let frozenLive = if case .live = format { !active && matchingSelection } else { false }
        let bytes = current || frozenLive ? result?.bytes : nil
        let status = updating ? "估算中…" : "—"

        HStack(spacing: 4) {
            Text(format.name)
            if let bytes {
                Text(ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file))
                    .fontWeight(.medium)
                    .foregroundStyle(.primary)
                    .monospacedDigit()
                    .contentTransition(reduceMotion ? .identity : .numericText(value: Double(bytes)))
            } else {
                Text(status)
            }
        }
        .foregroundStyle(.secondary)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: updating)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("预计\(format.name)大小")
        .accessibilityValue(bytes.map { ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .file) }
                            ?? (current ? "暂不可估算" : status))
        .help(format.help)
        .task(id: active ? request : nil, priority: .utility) {
            guard active, result?.request != request else { return }
            do {
                try await Task.sleep(for: format.delay)
                let bytes = try await estimate()
                try Task.checkCancellation()
                result = (request, bytes)
            } catch {
                if !Task.isCancelled { result = (request, nil) }
            }
        }
    }

    private func estimate() async throws -> Int {
        let sharesVideo = range.upperBound - range.lowerBound <= LivePhotoWriter.maximumMotionDuration
        switch format {
        case .gif(let fps, let width, let compression, let caption, let playback):
            return try await GIFWriter.estimateSize(clip: clip, range: range, fps: fps,
                                                    maximumWidth: width, compression: compression, crop: crop,
                                                    caption: caption, playback: playback)
        case .video where sharesVideo:
            return try await studio.shortVideoForEstimate(clip: clip, range: range, crop: crop).bytes
        case .video:
            return try await VideoWriter.estimateSize(clip: clip, range: range, crop: crop)
        case .live(let options):
            let video = sharesVideo ? try await studio.shortVideoForEstimate(clip: clip, range: range, crop: crop) : nil
            return try await LivePhotoWriter.estimateSize(clip: clip, range: range, options: options, crop: crop, using: video)
        }
    }
}

struct VideoPreview: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .none
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {}
}

private struct WindowReference: NSViewRepresentable {
    let receive: (NSWindow?) -> Void

    func makeNSView(context: Context) -> WindowView {
        let view = WindowView()
        view.receive = receive
        return view
    }
    func updateNSView(_ view: WindowView, context: Context) {}

    final class WindowView: NSView {
        var receive: (NSWindow?) -> Void = { _ in }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            window?.isOpaque = false
            window?.backgroundColor = .clear
            receive(window)
        }
    }
}
