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

    static func load(_ url: URL) async throws -> Clip {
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
                    encodedSize: size, preferredTransform: transform)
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

struct VideoCrop: Hashable, Sendable {
    let left: Double
    let top: Double
    let right: Double
    let bottom: Double

    init(rect: CGRect) {
        left = max(0, rect.minX)
        top = max(0, rect.minY)
        right = min(1, rect.maxX)
        bottom = min(1, rect.maxY)
    }

    func rect(in size: CGSize) -> CGRect {
        CGRect(x: left * size.width, y: top * size.height,
               width: (right - left) * size.width, height: (bottom - top) * size.height)
    }

    func pixelRect(in size: CGSize) -> CGRect {
        rect(in: size).integral.intersection(CGRect(origin: .zero, size: size))
    }
}

enum GIFWriter {
    static func write(
        clip: Clip, range: ClosedRange<Double>, fps: Int, maximumWidth: Int,
        compression: GIFCompression = .standard, crop: VideoCrop? = nil, to output: URL,
        compressor: URL? = Bundle.main.url(forAuxiliaryExecutable: "gifsicle"),
        progress: @Sendable (Double) async -> Void
    ) async throws {
        let (count, step) = try frameTiming(clip: clip, range: range, fps: fps)
        let size = outputSize(clip: clip, maximumWidth: maximumWidth, crop: crop)
        try await encode(clip: clip, start: range.lowerBound, step: step, frames: 0..<count,
                         size: size, crop: crop, compression: compression, to: output, compressor: compressor,
                         progress: progress)
    }

    static func estimateSize(
        clip: Clip, range: ClosedRange<Double>, fps: Int, maximumWidth: Int,
        compression: GIFCompression, crop: VideoCrop? = nil,
        compressor: URL? = Bundle.main.url(forAuxiliaryExecutable: "gifsicle")
    ) async throws -> Int {
        let (count, step) = try frameTiming(clip: clip, range: range, fps: fps)
        let size = outputSize(clip: clip, maximumWidth: maximumWidth, crop: crop)
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("KuangYing-estimate-\(UUID().uuidString).gif")
        defer { try? FileManager.default.removeItem(at: temp) }

        func measure(_ frames: some Collection<Int>) async throws -> Int {
            try await encode(clip: clip, start: range.lowerBound, step: step, frames: frames,
                             size: size, crop: crop, compression: compression, to: temp, compressor: compressor) { _ in }
            return try exportFileSize(temp)
        }

        let decoded = decodingSize(clip: clip, output: size, crop: crop)
        let framesPerSample = min(10, max(2, Int(36_000_000 / (decoded.width * decoded.height * 3))))
        let starts = [0, (count - framesPerSample) / 2, count - framesPerSample]
        let sampleCount = starts.count * framesPerSample
        guard count > sampleCount else { return try await measure(0..<count) }

        // Only extrapolate consecutive changes. Encode the sample starts together to count their transitions once.
        var changeBytes = 0
        for start in starts {
            let bytes = try await measure(start..<(start + framesPerSample))
            let firstFrame = try await measure(start..<(start + 1))
            changeBytes += max(0, bytes - firstFrame)
        }
        let startingBytes = try await measure(starts)
        let averageChange = Double(changeBytes) / Double(sampleCount - starts.count)
        let estimated = (Double(startingBytes) + averageChange * Double(count - starts.count)).rounded()
        guard let bytes = Int(exactly: estimated) else {
            throw MediaProblem(message: "预计文件过大，无法显示大小。")
        }
        return bytes
    }

    private static func frameTiming(clip: Clip, range: ClosedRange<Double>, fps: Int) throws -> (Int, Double) {
        let duration = range.upperBound - range.lowerBound
        let frames = (duration * Double(fps)).rounded(.up)
        guard duration.isFinite, duration > 0, fps > 0, frames < Double(Int.max),
              range.lowerBound >= 0, range.upperBound <= clip.duration else {
            throw MediaProblem(message: "请选择有效的导出片段。")
        }
        let count = max(1, Int(frames))
        return (count, duration / Double(count))
    }

    static func outputSize(clip: Clip, maximumWidth: Int, crop: VideoCrop?) -> CGSize {
        let source = crop?.pixelRect(in: clip.size).size ?? clip.size
        let limit = maximumWidth == 0 ? source.width : min(source.width, Double(maximumWidth))
        let width = max(1, limit.rounded(.down))
        let height = max(1, (source.height * width / max(1, source.width)).rounded())
        return CGSize(width: width, height: height)
    }

    private static func decodingSize(clip: Clip, output: CGSize, crop: VideoCrop?) -> CGSize {
        let region = crop?.rect(in: clip.size).size ?? clip.size
        let scale = min(1, max(output.width / region.width, output.height / region.height))
        return CGSize(width: (clip.size.width * scale).rounded(.up),
                      height: (clip.size.height * scale).rounded(.up))
    }

    private static func exportFrame(_ image: CGImage, crop: VideoCrop?, size: CGSize) throws -> CGImage {
        var frame = image
        if let crop {
            let region = crop.pixelRect(in: CGSize(width: image.width, height: image.height))
            guard let cropped = image.cropping(to: region) else {
                throw MediaProblem(message: "视频裁剪区域无效，请重新框选。")
            }
            frame = cropped
        }
        if frame.width == Int(size.width), frame.height == Int(size.height) { return frame }
        guard let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                                      bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
            throw MediaProblem(message: "无法调整 GIF 画面的尺寸。")
        }
        context.interpolationQuality = .high
        context.draw(frame, in: CGRect(origin: .zero, size: size))
        guard let resized = context.makeImage() else {
            throw MediaProblem(message: "无法生成 GIF 画面。")
        }
        return resized
    }

    private static func encode(
        clip: Clip, start: Double, step: Double, frames: some Collection<Int>, size: CGSize, crop: VideoCrop?,
        compression: GIFCompression, to output: URL, compressor: URL?,
        progress: @Sendable (Double) async -> Void
    ) async throws {
        try Task.checkCancellation()
        let frameCount = frames.count
        let generator = clip.imageGenerator(maximumSize: decodingSize(clip: clip, output: size, crop: crop), tolerance: 0)

        let directory = output.deletingLastPathComponent()
            .appendingPathComponent(".kuangying-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let staging = directory.appendingPathComponent("encoded.gif")
        let compressed = directory.appendingPathComponent("optimized.gif")
        guard let writer = CGImageDestinationCreateWithURL(staging as CFURL, UTType.gif.identifier as CFString,
                                                            frameCount, nil) else {
            throw MediaProblem(message: "无法在选定的位置创建 GIF。")
        }
        CGImageDestinationSetProperties(writer, [
            kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFLoopCount: 0]
        ] as CFDictionary)

        for (position, index) in frames.enumerated() {
            try Task.checkCancellation()
            let elapsed = Double(index) * step
            let time = clip.time(start + elapsed)
            let image = try await generator.image(at: time).image
            // GIF uses centiseconds. Round cumulative time to keep the loop in sync.
            let next = ((elapsed + step) * 100).rounded()
            let delay = max(0.02, (next - (elapsed * 100).rounded()) / 100)
            try autoreleasepool {
                let frame = try exportFrame(image, crop: crop, size: size)
                let properties = [kCGImagePropertyGIFDictionary: [
                    kCGImagePropertyGIFDelayTime: delay,
                    kCGImagePropertyGIFUnclampedDelayTime: delay
                ]]
                CGImageDestinationAddImage(writer, frame, properties as CFDictionary)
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
            try await optimize(staging, to: compressed, mode: compression, executable: compressor)
            if try exportFileSize(compressed) < exportFileSize(staging) { result = compressed }
        }
        try commitExport(result, to: output)
    }

    private static func optimize(_ input: URL, to output: URL, mode: GIFCompression, executable: URL) async throws {
        let process = Process()
        process.executableURL = executable
        let lossy = mode == .lossy ? ["--colors=96", "--lossy=40"] : []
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
        let source = clip.url.standardizedFileURL.resolvingSymlinksInPath()
        let destination = output.standardizedFileURL.resolvingSymlinksInPath()
        let keys: Set<URLResourceKey> = [.fileResourceIdentifierKey]
        let sourceID = try? source.resourceValues(forKeys: keys).fileResourceIdentifier
        let destinationID = try? destination.resourceValues(forKeys: keys).fileResourceIdentifier
        guard source != destination, sourceID?.isEqual(destinationID) != true else {
            throw MediaProblem(message: "请换一个文件名或保存位置，保留原视频。")
        }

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
        let region = crop.pixelRect(in: size)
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
