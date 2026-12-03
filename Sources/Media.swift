import AVFoundation
import Darwin
import ImageIO
import UniformTypeIdentifiers

let mediaTimescale: CMTimeScale = 60_000

struct MediaProblem: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

struct Clip: Sendable {
    let id = UUID()
    let url: URL
    let sourceStart: Double
    let duration: Double
    let size: CGSize
    let encodedSize: CGSize
    let preferredTransform: CGAffineTransform
    let gif: AnimatedGIF?

    static func load(_ url: URL) async throws -> Clip {
        if url.pathExtension.lowercased() == "gif" {
            let gif = try AnimatedGIF(url: url)
            return Clip(url: url, sourceStart: 0, duration: gif.duration, size: gif.size,
                        encodedSize: gif.size, preferredTransform: .identity, gif: gif)
        }
        let asset = AVURLAsset(url: url)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw MediaProblem(message: "这个文件没有可读取的视频轨道。")
        }
        let range = try await track.load(.timeRange)
        let start = max(0, range.start.seconds)
        let assetEnd = try await asset.load(.duration).seconds
        let end = min(range.end.seconds, assetEnd)
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let display = CGRect(origin: .zero, size: size).applying(transform).standardized.size
        guard start.isFinite, end.isFinite, end > start,
              display.width.isFinite, display.height.isFinite, display.width > 0, display.height > 0 else {
            throw MediaProblem(message: "无法读取视频的时长或尺寸。")
        }
        return Clip(url: url, sourceStart: start, duration: end - start, size: display,
                    encodedSize: size, preferredTransform: transform, gif: nil)
    }

    func time(_ offset: Double) -> CMTime {
        CMTime(seconds: sourceStart + offset, preferredTimescale: mediaTimescale)
    }

    func imageGenerator(maximumSize: CGSize, tolerance: Double) -> AVAssetImageGenerator {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maximumSize
        generator.requestedTimeToleranceBefore = CMTime(seconds: tolerance, preferredTimescale: mediaTimescale)
        generator.requestedTimeToleranceAfter = generator.requestedTimeToleranceBefore
        return generator
    }

    func frameReader(maximumSize: CGSize, tolerance: Double = 0) -> (Double) async throws -> CGImage {
        if let gif {
            return { time in try await gif.image(at: gif.index(at: time), maximumSize: maximumSize) }
        }
        let generator = imageGenerator(maximumSize: maximumSize, tolerance: tolerance)
        return { offset in try await generator.image(at: time(offset)).image }
    }
}

enum GIFCompression: String, CaseIterable, Sendable {
    case standard = "标准"
    case lossless = "无损压缩"
    case lossy = "有损压缩"

    var help: String {
        switch self {
        case .standard: "使用标准 GIF 编码"
        case .lossless: "优化帧之间的重复数据，保持 GIF 的画面和播放时长"
        case .lossy: "减少颜色并合并相近像素，文件通常更小"
        }
    }
}

enum GIFCanvas: Equatable, Sendable {
    case source, sticker
}

enum GIFSettings: Equatable, Sendable {
    case manual(fps: Int, maximumWidth: Int, compression: GIFCompression)
    case limited(bytes: Int, canvas: GIFCanvas = .source)
}

struct GIFPlayback: Hashable, Sendable {
    enum Direction: String, CaseIterable, Sendable {
        case forward = "正放"
        case reverse = "倒放"
        case bounce = "往返"
    }

    enum Speed: Double, CaseIterable, Sendable {
        case half = 0.5
        case normal = 1
        case faster = 1.5
        case double = 2

        var label: String { "\(rawValue.formatted())×" }
    }

    var direction: Direction = .forward
    var speed: Speed = .normal
}

struct VideoCrop: Hashable, Sendable {
    let left: Double
    let top: Double
    let right: Double
    let bottom: Double
    let ratio: CropRatio

    init(rect: CGRect, ratio: CropRatio = .free) {
        left = max(0, rect.minX)
        top = max(0, rect.minY)
        right = min(1, rect.maxX)
        bottom = min(1, rect.maxY)
        self.ratio = ratio
    }

    func rect(in size: CGSize) -> CGRect {
        CGRect(x: left * size.width, y: top * size.height,
               width: (right - left) * size.width, height: (bottom - top) * size.height)
    }

    func pixelRect(in size: CGSize, alignment: Int = 1) -> CGRect {
        let bounds = CGRect(origin: .zero, size: size)
        let area = rect(in: size)
        guard ratio != .free else { return area.integral.intersection(bounds) }
        guard let fitted = ratio.pixelSize(fitting: area.intersection(bounds).size, alignment: alignment) else {
            return .null
        }
        let x = min((size.width - fitted.width).rounded(.down), max(0, (area.midX - fitted.width / 2).rounded()))
        let y = min((size.height - fitted.height).rounded(.down), max(0, (area.midY - fitted.height / 2).rounded()))
        return CGRect(origin: CGPoint(x: x, y: y), size: fitted)
    }
}

enum GIFWriter {
    private struct Timing {
        let range: ClosedRange<Double>
        let sourceCount: Int
        let gifOffsets: [Double]?
        let playback: GIFPlayback

        var count: Int {
            sourceCount + (playback.direction == .bounce ? max(0, sourceCount - 2) : 0)
        }

        private func sourceTime(_ index: Int) -> Double {
            if index == sourceCount { return range.upperBound }
            return gifOffsets?[index]
                ?? (range.lowerBound + (range.upperBound - range.lowerBound) * Double(index) / Double(sourceCount))
        }

        func sample(_ index: Int) -> (time: Double, ticks: Int) {
            let sourceIndex: Int
            let elapsed: Double
            let duration = range.upperBound - range.lowerBound
            if playback.direction == .reverse {
                sourceIndex = sourceCount - 1 - index
                elapsed = range.upperBound - sourceTime(sourceIndex + 1)
            } else if index >= sourceCount {
                sourceIndex = sourceCount - 2 - (index - sourceCount)
                elapsed = duration + sourceTime(sourceCount - 1) - sourceTime(sourceIndex + 1)
            } else {
                sourceIndex = index
                elapsed = sourceTime(sourceIndex) - range.lowerBound
            }
            let time = sourceTime(sourceIndex)
            let delay = sourceTime(sourceIndex + 1) - time
            let tickRate = 100 / playback.speed.rawValue
            // Round cumulative centiseconds to keep the loop in sync. Allow for floating-point error at a half tick.
            func roundedTicks(_ offset: Double) -> Double { (offset * tickRate + 0.000_001).rounded() }
            let ticks = Int(roundedTicks(elapsed + delay) - roundedTicks(elapsed))
            return (time, max(gifOffsets == nil ? 2 : 1, ticks))
        }
    }

    private struct Quality {
        let edge: Int
        let fps: Int
        let colors: Int

        static let steps = [
            Quality(edge: 720, fps: 15, colors: 256),
            Quality(edge: 640, fps: 15, colors: 128),
            Quality(edge: 480, fps: 15, colors: 96),
            Quality(edge: 384, fps: 12, colors: 96),
            Quality(edge: 320, fps: 12, colors: 64),
            Quality(edge: 256, fps: 10, colors: 64),
            Quality(edge: 192, fps: 8, colors: 48),
            Quality(edge: 144, fps: 6, colors: 32)
        ]

        static let stickerSteps = [
            Quality(edge: 240, fps: 15, colors: 256),
            Quality(edge: 240, fps: 12, colors: 128),
            Quality(edge: 240, fps: 10, colors: 96),
            Quality(edge: 240, fps: 8, colors: 64),
            Quality(edge: 240, fps: 6, colors: 48),
            Quality(edge: 240, fps: 5, colors: 32)
        ]

        func between(_ higher: Quality, fraction: Double) -> Quality {
            func blend(_ lower: Int, _ upper: Int) -> Int {
                lower + Int((Double(upper - lower) * fraction).rounded())
            }
            return Quality(edge: blend(edge, higher.edge), fps: blend(fps, higher.fps),
                           colors: blend(colors, higher.colors))
        }

        func size(for source: CGSize, ratio: CropRatio, canvas: GIFCanvas) -> CGSize {
            if canvas == .sticker { return CGSize(width: edge, height: edge) }
            let scale = min(1, Double(edge) / max(source.width, source.height))
            let scaled = CGSize(width: source.width * scale, height: source.height * scale)
            return ratio.pixelSize(fitting: scaled)
                ?? CGSize(width: max(1, scaled.width.rounded()), height: max(1, scaled.height.rounded()))
        }
    }

    final class Prepared: Identifiable, Sendable {
        let url: URL
        let size: CGSize
        let bytes: Int

        fileprivate init(url: URL, size: CGSize, bytes: Int) {
            self.url = url
            self.size = size
            self.bytes = bytes
        }

        deinit { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }

        func save(to output: URL, preserving source: URL? = nil) async throws {
            try Task.checkCancellation()
            if let source { try protectOriginal(source, from: output) }
            let staging = output.deletingLastPathComponent().appendingPathComponent(".kuangying-\(UUID()).gif")
            defer { try? FileManager.default.removeItem(at: staging) }
            try FileManager.default.copyItem(at: url, to: staging)
            try commitExport(staging, to: output)
        }
    }

    static func prepare(
        clip: Clip, range: ClosedRange<Double>, settings: GIFSettings, crop: VideoCrop?, name: String,
        caption: GIFCaption? = nil, playback: GIFPlayback = GIFPlayback(),
        compressor: URL? = Bundle.main.url(forAuxiliaryExecutable: "gifsicle"),
        progress: @Sendable (Double) async -> Void
    ) async throws -> Prepared {
        try Task.checkCancellation()
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("KuangYing-gif-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        var keepFile = false
        defer { if !keepFile { try? FileManager.default.removeItem(at: directory) } }
        let output = directory.appendingPathComponent(exportFileStem(name, fallback: "动图")).appendingPathExtension("gif")
        let size: CGSize
        switch settings {
        case .manual(let fps, let width, let compression):
            size = outputSize(clip: clip, maximumWidth: width, crop: crop)
            try await write(clip: clip, range: range, fps: fps, maximumWidth: width, compression: compression,
                            crop: crop, caption: caption, playback: playback, to: output,
                            compressor: compressor, progress: progress)
        case .limited(let bytes, let canvas):
            size = try await fit(clip: clip, range: range, crop: crop, caption: caption, playback: playback,
                                 limit: bytes, canvas: canvas,
                                 to: output, compressor: compressor, progress: progress)
        }
        let bytes = try exportFileSize(output)
        await progress(1)
        try Task.checkCancellation()
        keepFile = true
        return Prepared(url: output, size: size, bytes: bytes)
    }

    private static func fit(
        clip: Clip, range: ClosedRange<Double>, crop: VideoCrop?, caption: GIFCaption?, playback: GIFPlayback,
        limit: Int, canvas: GIFCanvas, to output: URL, compressor: URL?, progress: @Sendable (Double) async -> Void
    ) async throws -> CGSize {
        guard limit > 0 else { throw MediaProblem(message: "请输入大于 0 的 GIF 大小上限。") }
        let qualities = canvas == .sticker ? Quality.stickerSteps : Quality.steps
        let source = outputSize(clip: clip, maximumWidth: 0, crop: crop)
        let ratio = crop?.ratio ?? .free
        let sizes = qualities.map { $0.size(for: source, ratio: ratio, canvas: canvas) }
        var start = 0
        var completed = 0.0
        let originalTiming = try frameTiming(clip: clip, range: range, fps: qualities[0].fps, playback: playback)
        let area = imageArea(clip: clip, crop: crop, size: sizes[0], canvas: canvas)
        let decoded = decodingSize(clip: clip, output: area.size, crop: crop)
        if originalTiming.count > fullEstimateLimit(decoded: decoded) {
            let estimate = try await estimateSize(clip: clip, range: range, fps: qualities[0].fps, size: sizes[0],
                                                  compression: .lossless, crop: crop, caption: caption,
                                                  playback: playback, canvas: canvas, compressor: compressor)
            let pixelsPerSecond = sizes[0].width * sizes[0].height * Double(qualities[0].fps)
            let likelyFit = qualities.indices.first { index in
                let pixels = sizes[index].width * sizes[index].height * Double(qualities[index].fps)
                return Double(estimate) * pixels / pixelsPerSecond <= Double(limit)
            } ?? qualities.count - 1
            // Start one step higher because the estimate cannot predict palette and motion savings exactly.
            start = max(0, likelyFit - 1)
            completed = 0.1
            await progress(completed)
        }

        let base = completed
        let refinementCount = 3
        let slice = (1 - base) / Double(qualities.count - start + refinementCount)
        let candidate = output.deletingLastPathComponent().appendingPathComponent("trial-\(UUID()).gif")
        defer { try? FileManager.default.removeItem(at: candidate) }

        func attempt(_ quality: Quality, number: Int) async throws -> Int {
            let timing = try frameTiming(clip: clip, range: range, fps: quality.fps, playback: playback)
            let offset = base + Double(number) * slice
            try await encode(clip: clip, timing: timing, frames: 0..<timing.count,
                             size: quality.size(for: source, ratio: ratio, canvas: canvas),
                             crop: crop, caption: caption, canvas: canvas, compression: quality.colors == 256 ? .lossless : .lossy,
                             colors: quality.colors, to: candidate, compressor: compressor) { fraction in
                await progress(offset + fraction * slice)
            }
            return try exportFileSize(candidate)
        }

        for index in start..<qualities.count {
            let quality = qualities[index]
            let number = index - start
            let bytes = try await attempt(quality, number: number)
            guard bytes <= limit else { continue }
            try commitExport(candidate, to: output)
            guard index > 0, Double(bytes) < Double(limit) * 0.95 else { return sizes[index] }

            let higher = qualities[index - 1]
            var lowerBound = 0.0
            var upperBound = 1.0
            var best = quality
            do {
                for trial in 1...refinementCount {
                    let fraction = (lowerBound + upperBound) / 2
                    let next = quality.between(higher, fraction: fraction)
                    let bytes = try await attempt(next, number: number + trial)
                    if bytes <= limit {
                        try commitExport(candidate, to: output)
                        best = next
                        lowerBound = fraction
                        if Double(bytes) >= Double(limit) * 0.95 { break }
                    } else {
                        upperBound = fraction
                    }
                }
            } catch {
                // An optional quality trial can fail after a valid file has already been prepared.
                try Task.checkCancellation()
            }
            return best.size(for: source, ratio: ratio, canvas: canvas)
        }
        let formatted = ByteCountFormatter.string(fromByteCount: Int64(limit), countStyle: .decimal)
        throw MediaProblem(message: "最低画质仍超过 \(formatted)。缩短选段或裁小画面后再试。")
    }

    static func write(
        clip: Clip, range: ClosedRange<Double>, fps: Int, maximumWidth: Int,
        compression: GIFCompression = .standard, crop: VideoCrop? = nil, caption: GIFCaption? = nil,
        playback: GIFPlayback = GIFPlayback(), to output: URL,
        compressor: URL? = Bundle.main.url(forAuxiliaryExecutable: "gifsicle"),
        progress: @Sendable (Double) async -> Void
    ) async throws {
        try protectOriginal(clip.url, from: output)
        let timing = try frameTiming(clip: clip, range: range, fps: fps, playback: playback)
        let size = outputSize(clip: clip, maximumWidth: maximumWidth, crop: crop)
        try await encode(clip: clip, timing: timing, frames: 0..<timing.count,
                         size: size, crop: crop, caption: caption, compression: compression, to: output, compressor: compressor,
                         progress: progress)
    }

    static func estimateSize(
        clip: Clip, range: ClosedRange<Double>, fps: Int, maximumWidth: Int,
        compression: GIFCompression, crop: VideoCrop? = nil, caption: GIFCaption? = nil, playback: GIFPlayback = GIFPlayback(),
        compressor: URL? = Bundle.main.url(forAuxiliaryExecutable: "gifsicle")
    ) async throws -> Int {
        let size = outputSize(clip: clip, maximumWidth: maximumWidth, crop: crop)
        return try await estimateSize(clip: clip, range: range, fps: fps, size: size, compression: compression,
                                      crop: crop, caption: caption, playback: playback, compressor: compressor)
    }

    private static func estimateSize(
        clip: Clip, range: ClosedRange<Double>, fps: Int, size: CGSize, compression: GIFCompression,
        crop: VideoCrop?, caption: GIFCaption?, playback: GIFPlayback, canvas: GIFCanvas = .source, compressor: URL?
    ) async throws -> Int {
        let timing = try frameTiming(clip: clip, range: range, fps: fps, playback: playback)
        let count = timing.count
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("KuangYing-estimate-\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: temp) }

        func measure(_ frames: some Collection<Int>) async throws -> Int {
            try await encode(clip: clip, timing: timing, frames: frames,
                             size: size, crop: crop, caption: caption, canvas: canvas, compression: compression, to: temp,
                             compressor: compressor) { _ in }
            return try exportFileSize(temp)
        }

        let area = imageArea(clip: clip, crop: crop, size: size, canvas: canvas)
        let decoded = decodingSize(clip: clip, output: area.size, crop: crop)
        guard count > fullEstimateLimit(decoded: decoded) else { return try await measure(0..<count) }

        let windows = 7
        let framesPerSample = min(6, max(2, fullEstimateLimit(decoded: decoded) / windows))
        guard count > windows * framesPerSample else { return try await measure(0..<count) }
        let lastStart = count - framesPerSample
        var starts = (0..<windows).map { index in
            Int((Double(lastStart) * Double(index) / Double(windows - 1)).rounded())
        }
        if let hot = try await mostChangedFrame(clip: clip, timing: timing, crop: crop) {
            let start = min(lastStart, max(0, hot - framesPerSample / 2))
            if !starts.contains(where: { abs($0 - start) < framesPerSample }) {
                starts.append(start)
                starts.sort()
            }
        }

        // Only extrapolate consecutive changes. Encode the sample starts together to count their transitions once.
        var changeBytes = 0
        for start in starts {
            let bytes = try await measure(start..<(start + framesPerSample))
            let firstFrame = try await measure(start..<(start + 1))
            changeBytes += max(0, bytes - firstFrame)
        }
        let startingBytes = try await measure(starts)
        let averageChange = Double(changeBytes) / Double(starts.count * (framesPerSample - 1))
        let estimated = (Double(startingBytes) + averageChange * Double(count - starts.count)).rounded()
        guard let bytes = Int(exactly: estimated) else {
            throw MediaProblem(message: "预计文件过大，无法显示大小。")
        }
        return bytes
    }

    private static func fullEstimateLimit(decoded: CGSize) -> Int {
        let pixels = max(1, decoded.width * decoded.height)
        return Int(min(240, max(4, 16_000_000 / pixels)))
    }

    private static func mostChangedFrame(clip: Clip, timing: Timing, crop: VideoCrop?) async throws -> Int? {
        let read = clip.frameReader(maximumSize: CGSize(width: 96, height: 96))
        let probeCount = 24
        var bestScore = 0
        var strongest: Int?
        for probe in 0...probeCount {
            try Task.checkCancellation()
            let index = Int(Double(timing.count - 2) * Double(probe) / Double(probeCount))
            guard let first = try? await read(timing.sample(index).time),
                  let second = try? await read(timing.sample(index + 1).time),
                  let before = motionSample(first, crop: crop), let after = motionSample(second, crop: crop)
            else { continue }
            let score = zip(before, after).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }
            if score > bestScore {
                bestScore = score
                strongest = index
            }
        }
        try Task.checkCancellation()
        return strongest
    }

    private static func motionSample(_ image: CGImage, crop: VideoCrop?) -> [UInt8]? {
        let side = 20
        let frame: CGImage
        if let crop {
            let size = CGSize(width: image.width, height: image.height)
            let region = crop.rect(in: size).integral.intersection(CGRect(origin: .zero, size: size))
            guard let cropped = image.cropping(to: region) else { return nil }
            frame = cropped
        } else {
            frame = image
        }
        var bytes = [UInt8](repeating: 0, count: side * side)
        let drew = bytes.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8,
                                          bytesPerRow: side, space: CGColorSpaceCreateDeviceGray(),
                                          bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            context.draw(frame, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        return drew ? bytes : nil
    }

    private static func frameTiming(
        clip: Clip, range: ClosedRange<Double>, fps: Int, playback: GIFPlayback
    ) throws -> Timing {
        let duration = range.upperBound - range.lowerBound
        let speed = playback.speed.rawValue
        guard duration > 0, duration / speed < Double(Int.max) / 400, fps >= 0,
              range.lowerBound >= 0, range.upperBound <= clip.duration else {
            throw MediaProblem(message: "请选择有效的导出片段。")
        }
        if let gif = clip.gif {
            let first = gif.index(at: range.lowerBound)
            let last = gif.index(at: range.upperBound.nextDown)
            let spacing = fps == 0 ? (speed > 1 ? speed / 100 : 0) : speed / Double(fps)
            var offsets = [range.lowerBound]
            var previous = range.lowerBound
            if last > first {
                for index in (first + 1)...last {
                    try Task.checkCancellation()
                    let time = gif.frameStarts[index]
                    guard time - previous + 0.000_001 >= spacing else { continue }
                    offsets.append(time)
                    previous = time
                }
            }
            return Timing(range: range, sourceCount: offsets.count, gifOffsets: offsets, playback: playback)
        }
        let frames = (duration * Double(fps) / speed).rounded(.up)
        guard fps > 0, frames < Double(Int.max / 2) else {
            throw MediaProblem(message: "请选择有效的帧率或缩短导出片段。")
        }
        return Timing(range: range, sourceCount: max(1, Int(frames)), gifOffsets: nil, playback: playback)
    }

    static func outputSize(clip: Clip, maximumWidth: Int, crop: VideoCrop?) -> CGSize {
        let source = crop?.pixelRect(in: clip.size).size ?? clip.size
        let limit = maximumWidth == 0 ? source.width : min(source.width, Double(maximumWidth))
        let width = max(1, limit.rounded(.down))
        let height = source.height * width / max(1, source.width)
        return crop?.ratio.pixelSize(fitting: CGSize(width: width, height: height))
            ?? CGSize(width: width, height: max(1, height.rounded()))
    }

    private static func decodingSize(clip: Clip, output: CGSize, crop: VideoCrop?) -> CGSize {
        let region = crop?.rect(in: clip.size).size ?? clip.size
        let scale = min(1, max(output.width / region.width, output.height / region.height))
        return CGSize(width: (clip.size.width * scale).rounded(.up),
                      height: (clip.size.height * scale).rounded(.up))
    }

    private static func imageArea(clip: Clip, crop: VideoCrop?, size: CGSize, canvas: GIFCanvas) -> CGRect {
        let bounds = CGRect(origin: .zero, size: size)
        guard canvas == .sticker else { return bounds }
        let content = crop?.pixelRect(in: clip.size).size ?? clip.size
        guard content.width > 0, content.height > 0 else { return bounds }
        return AVMakeRect(aspectRatio: content, insideRect: bounds)
    }

    private static func exportFrame(
        _ image: CGImage, crop: VideoCrop?, sourceSize: CGSize, size: CGSize, area: CGRect, caption: GIFCaption.Layout?
    ) throws -> CGImage {
        var frame = image
        if let crop {
            let decoded = CGSize(width: image.width, height: image.height)
            let region = decoded == sourceSize ? crop.pixelRect(in: decoded)
                : crop.rect(in: decoded).integral.intersection(CGRect(origin: .zero, size: decoded))
            guard let cropped = image.cropping(to: region) else {
                throw MediaProblem(message: "画面裁剪区域无效，请重新框选。")
            }
            frame = cropped
        }
        if caption == nil, frame.width == Int(size.width), frame.height == Int(size.height) { return frame }
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw MediaProblem(message: "无法调整 GIF 画面的尺寸。")
        }
        context.interpolationQuality = .high
        context.draw(frame, in: area)
        context.translateBy(x: area.minX, y: area.minY)
        caption?.draw(in: context)
        guard let resized = context.makeImage() else {
            throw MediaProblem(message: "无法生成 GIF 画面。")
        }
        return resized
    }

    private static func encode(
        clip: Clip, timing: Timing, frames: some Collection<Int>, size: CGSize, crop: VideoCrop?, caption: GIFCaption?,
        canvas: GIFCanvas = .source, compression: GIFCompression, colors: Int = 96, to output: URL, compressor: URL?,
        progress: @Sendable (Double) async -> Void
    ) async throws {
        try Task.checkCancellation()
        let frameCount = frames.count
        // GIF stores each frame delay in an unsigned 16-bit field.
        let maxTicks = 65_535
        let imageCount = timing.gifOffsets == nil ? frameCount : frames.reduce(0) { count, index in
            count + (timing.sample(index).ticks - 1) / maxTicks + 1
        }
        let area = imageArea(clip: clip, crop: crop, size: size, canvas: canvas)
        let readFrame = clip.frameReader(maximumSize: decodingSize(clip: clip, output: area.size, crop: crop))
        let layout = caption?.layout(in: area.size)

        let directory = output.deletingLastPathComponent()
            .appendingPathComponent(".kuangying-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let staging = directory.appendingPathComponent("encoded.gif")
        let compressed = directory.appendingPathComponent("optimized.gif")
        guard let writer = CGImageDestinationCreateWithURL(staging as CFURL, UTType.gif.identifier as CFString,
                                                            imageCount, nil) else {
            throw MediaProblem(message: "无法在选定的位置创建 GIF。")
        }
        if let loopCount = clip.gif == nil ? 0 : clip.gif?.loopCount {
            CGImageDestinationSetProperties(writer, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: loopCount]
            ] as CFDictionary)
        }

        for (position, index) in frames.enumerated() {
            try Task.checkCancellation()
            let sample = timing.sample(index)
            let image = try await readFrame(sample.time)
            try autoreleasepool {
                let frame = try exportFrame(image, crop: crop, sourceSize: clip.size, size: size, area: area, caption: layout)
                var ticks = sample.ticks
                while ticks > 0 {
                    let chunk = min(ticks, maxTicks)
                    let delay = Double(chunk) / 100
                    let properties = [kCGImagePropertyGIFDictionary: [
                        kCGImagePropertyGIFDelayTime: delay,
                        kCGImagePropertyGIFUnclampedDelayTime: delay
                    ]]
                    CGImageDestinationAddImage(writer, frame, properties as CFDictionary)
                    ticks -= chunk
                }
            }
            if position % max(1, frameCount / 100) == 0 {
                await progress(0.95 * Double(position + 1) / Double(frameCount))
            }
        }
        try Task.checkCancellation()
        guard CGImageDestinationFinalize(writer) else {
            throw MediaProblem(message: "GIF 写入失败，请检查可用空间，或缩短片段后重试。")
        }
        try Task.checkCancellation()
        var result = staging
        if compression != .standard {
            guard let compressor else {
                throw MediaProblem(message: "找不到 GIF 压缩组件，请重新打开完整的应用包。")
            }
            await progress(0.97)
            try await optimize(staging, to: compressed, mode: compression, colors: colors, executable: compressor)
            if try exportFileSize(compressed) < exportFileSize(staging) { result = compressed }
        }
        try commitExport(result, to: output)
    }

    private static func optimize(
        _ input: URL, to output: URL, mode: GIFCompression, colors: Int, executable: URL
    ) async throws {
        let process = Process()
        process.executableURL = executable
        let lossy = mode == .lossy ? ["--colors=\(colors)", "--lossy=40"] : []
        process.arguments = ["-O3", "-Okeep-empty"] + lossy + ["-o", output.path, input.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let status = try await withCheckedThrowingContinuation {
                (continuation: CheckedContinuation<Int32, Error>) in
                process.terminationHandler = { continuation.resume(returning: $0.terminationStatus) }
                do {
                    try process.run()
                    if Task.isCancelled, process.isRunning { process.terminate() }
                } catch {
                    continuation.resume(throwing: error)
                }
            }
            try Task.checkCancellation()
            guard status == 0 else {
                throw MediaProblem(message: "GIF 压缩失败，可以选择「标准」导出或缩短片段后重试。")
            }
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

enum VideoWriter {
    final class Estimate: Sendable {
        let url: URL
        let bytes: Int

        fileprivate init(url: URL, bytes: Int) {
            self.url = url
            self.bytes = bytes
        }

        deinit { try? FileManager.default.removeItem(at: url) }
    }

    static func encodeEstimate(clip: Clip, range: ClosedRange<Double>, crop: VideoCrop?) async throws -> Estimate {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("KuangYing-video-estimate-\(UUID().uuidString).mp4")
        do {
            try await write(clip: clip, range: range, crop: crop, to: url) { _ in }
            return Estimate(url: url, bytes: try exportFileSize(url))
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    static func estimateSize(clip: Clip, range: ClosedRange<Double>, crop: VideoCrop?) async throws -> Int {
        let duration = range.upperBound - range.lowerBound
        guard duration > 0, range.lowerBound >= 0, range.upperBound <= clip.duration else {
            throw MediaProblem(message: "请选择有效的视频片段。")
        }
        // Very short encodes can use a noticeably different bit rate from a continuous video.
        let sampleDuration = 6.0
        let samples: [ClosedRange<Double>]
        if duration <= 2 * sampleDuration {
            samples = [range]
        } else {
            let half = duration / 2
            let firstStart = range.lowerBound + (half - sampleDuration) / 2
            samples = [firstStart, firstStart + half].map {
                $0...min(range.upperBound, $0 + sampleDuration)
            }
        }

        var bytes = 0
        var sampled = 0.0
        for sample in samples {
            let encoded = try await encodeEstimate(clip: clip, range: sample, crop: crop)
            bytes += encoded.bytes
            sampled += sample.upperBound - sample.lowerBound
        }
        try Task.checkCancellation()
        guard let estimate = Int(exactly: (Double(bytes) * duration / sampled).rounded()) else {
            throw MediaProblem(message: "预计视频文件过大，无法显示大小。")
        }
        return estimate
    }

    static func write(
        clip: Clip, range: ClosedRange<Double>, crop: VideoCrop? = nil, to output: URL,
        progress: @escaping @Sendable (Double) async -> Void
    ) async throws {
        try Task.checkCancellation()
        guard range.lowerBound >= 0, range.upperBound <= clip.duration,
              range.upperBound > range.lowerBound else {
            throw MediaProblem(message: "请选择有效的视频片段。")
        }
        try protectOriginal(clip.url, from: output)

        let asset = AVURLAsset(url: clip.url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetHighestQuality),
              session.supportedFileTypes.contains(.mp4) else {
            throw MediaProblem(message: "无法将这个视频导出为 MP4。")
        }
        session.timeRange = CMTimeRange(start: clip.time(range.lowerBound), end: clip.time(range.upperBound))
        if let crop {
            session.videoComposition = try await videoComposition(for: asset, clip: clip, crop: crop,
                                                                  timeRange: session.timeRange)
        }

        let staging = output.deletingLastPathComponent().appendingPathComponent(".kuangying-\(UUID().uuidString).mp4")
        defer { try? FileManager.default.removeItem(at: staging) }
        let states = session.states(updateInterval: 0.15)
        try await withThrowingTaskGroup(of: Void.self) { group in
            group.addTask {
                for await state in states {
                    if case .exporting(let status) = state {
                        await progress(status.fractionCompleted)
                    }
                }
            }
            defer { group.cancelAll() }
            do {
                try await session.export(to: staging, as: .mp4)
            } catch {
                try Task.checkCancellation()
                throw error
            }
        }
        try commitExport(staging, to: output)
    }

    static func croppedRegion(_ crop: VideoCrop, in size: CGSize) -> CGRect? {
        let region = crop.pixelRect(in: size, alignment: 2)
        guard !region.isNull, region.width >= 2, region.height >= 2 else { return nil }
        return CGRect(x: region.minX, y: region.minY,
                      width: (region.width / 2).rounded(.down) * 2,
                      height: (region.height / 2).rounded(.down) * 2)
    }

    private static func videoComposition(
        for asset: AVAsset, clip: Clip, crop: VideoCrop, timeRange: CMTimeRange
    ) async throws -> AVVideoComposition {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else {
            throw MediaProblem(message: "这个文件没有可读取的视频轨道。")
        }
        guard let region = croppedRegion(crop, in: clip.size) else {
            throw MediaProblem(message: "画面选区太小，请扩大后再导出视频。")
        }
        let oriented = CGRect(origin: .zero, size: clip.encodedSize).applying(clip.preferredTransform)
        let transform = clip.preferredTransform.concatenating(CGAffineTransform(
            translationX: -oriented.minX - region.minX, y: -oriented.minY - region.minY
        ))
        let layer = AVMutableVideoCompositionLayerInstruction(assetTrack: track)
        layer.setTransform(transform, at: timeRange.start)
        let instruction = AVMutableVideoCompositionInstruction()
        instruction.timeRange = timeRange
        instruction.layerInstructions = [layer]
        let composition = AVMutableVideoComposition()
        composition.sourceTrackIDForFrameTiming = track.trackID
        let frameDuration = try await track.load(.minFrameDuration)
        composition.frameDuration = frameDuration.isNumeric && frameDuration > .zero
            ? frameDuration : CMTime(value: 1, timescale: 30)
        composition.renderSize = region.size
        composition.instructions = [instruction]
        return composition
    }
}

func exportFileSize(_ url: URL) throws -> Int {
    let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
    guard let bytes = (attributes[.size] as? NSNumber)?.intValue, bytes > 0 else {
        throw MediaProblem(message: "无法读取导出文件大小。")
    }
    return bytes
}

func exportFileStem(_ name: String, fallback: String = "片段") -> String {
    let separators = CharacterSet(charactersIn: "/:").union(.controlCharacters)
    let cleaned = name.components(separatedBy: separators).joined(separator: "-")
        .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: ".")))
    var bytes = 0
    let prefix = cleaned.unicodeScalars.prefix { scalar in
        bytes += String(scalar).utf8.count
        return bytes <= 220
    }
    return prefix.isEmpty ? fallback : String(prefix)
}

func moveExportToAvailableName(_ source: URL, in directory: URL, basename: String, fileExtension: String? = nil) throws -> URL {
    var suffix = 1
    while true {
        try Task.checkCancellation()
        let name = suffix == 1 ? basename : "\(basename)-\(suffix)"
        let component = directory.appendingPathComponent(name, isDirectory: fileExtension == nil)
        let target = fileExtension.map { component.appendingPathExtension($0) } ?? component
        // All callers stage in the destination directory. Claim the name and move in one operation.
        let failure = source.withUnsafeFileSystemRepresentation { from in
            target.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { return EINVAL }
                if Darwin.renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 { return 0 }
                let code = errno
                return code == ENOTSUP ? moveWithReservedName(from, to, directory: fileExtension == nil) : code
            }
        }
        if failure == 0 { return target }
        guard failure == EEXIST else { throw POSIXError(POSIXErrorCode(rawValue: failure) ?? .EIO) }
        suffix += 1
    }
}

private func moveWithReservedName(_ source: UnsafePointer<CChar>, _ target: UnsafePointer<CChar>, directory: Bool) -> Int32 {
    // Some removable and network volumes lack RENAME_EXCL. Reserve an empty destination there.
    if directory {
        guard Darwin.mkdir(target, 0o700) == 0 else { return errno }
    } else {
        let descriptor = Darwin.open(target, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else { return errno }
        Darwin.close(descriptor)
    }
    if Darwin.rename(source, target) == 0 { return 0 }
    let code = errno
    if directory { Darwin.rmdir(target) } else { Darwin.unlink(target) }
    return code == EEXIST ? EIO : code
}

private func protectOriginal(_ input: URL, from output: URL) throws {
    let source = input.standardizedFileURL.resolvingSymlinksInPath()
    let destination = output.standardizedFileURL.resolvingSymlinksInPath()
    let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
    let sourceID = try? source.resourceValues(forKeys: keys).fileResourceIdentifier
    let destinationID = try? destination.resourceValues(forKeys: keys).fileResourceIdentifier
    guard source != destination, sourceID?.isEqual(destinationID) != true else {
        throw MediaProblem(message: "请另选文件名或保存位置，以保留原素材。")
    }
}

private func commitExport(_ staging: URL, to output: URL) throws {
    try Task.checkCancellation()
    let renamed = staging.withUnsafeFileSystemRepresentation { source in
        output.withUnsafeFileSystemRepresentation { target in
            Darwin.rename(source, target)
        }
    }
    guard renamed == 0 else {
        throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
