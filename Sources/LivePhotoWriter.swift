import AVFoundation
import ImageIO
import Photos
import UniformTypeIdentifiers

enum LivePhotoWriter {
    static let maximumMotionDuration = 3.0
    private static let stillImageTime = AVMetadataIdentifier(rawValue: "mdta/com.apple.quicktime.still-image-time")

    static func estimateSize(
        clip: Clip, range: ClosedRange<Double>, playhead: Double, crop: VideoCrop?, using video: VideoWriter.Estimate? = nil
    ) async throws -> Int {
        try Task.checkCancellation()
        let fileManager = FileManager.default
        let temporary = fileManager.temporaryDirectory
            .appendingPathComponent("KuangYing-live-estimate-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: temporary) }
        let pair: URL
        if let video {
            // Keep the temporary MP4 alive if the selection changes during this estimate.
            defer { withExtendedLifetime(video) {} }
            let offset = coverTime(in: range, playhead: playhead) - range.lowerBound
            try await writePair(from: video.url, coverOffset: offset, in: temporary, basename: "estimate-Live") { _ in }
            pair = temporary
        } else {
            pair = try await write(clip: clip, range: range, playhead: playhead, crop: crop,
                                   in: temporary, name: "estimate") { _ in }
        }
        let files = try fileManager.contentsOfDirectory(at: pair, includingPropertiesForKeys: nil)
        try Task.checkCancellation()
        return try files.reduce(0) { try $0 + exportFileSize($1) }
    }

    static func write(
        clip: Clip, range: ClosedRange<Double>, playhead: Double, crop: VideoCrop?,
        in directory: URL, name: String, progress: @escaping @Sendable (Double) async -> Void
    ) async throws -> URL {
        try Task.checkCancellation()
        let selectionLength = range.upperBound - range.lowerBound
        guard selectionLength > 0, range.lowerBound >= 0, range.upperBound <= clip.duration else {
            throw MediaProblem(message: "请选择有效的 Live Photo 片段。")
        }
        let cover = coverTime(in: range, playhead: playhead)
        var selection = range
        if selectionLength > maximumMotionDuration {
            let length = maximumMotionDuration
            let start = max(range.lowerBound, min(cover - length / 2, range.upperBound - length))
            selection = start...min(range.upperBound, start + length)
        }

        let fileManager = FileManager.default
        let staging = directory.appendingPathComponent(".kuangying-live-\(UUID().uuidString)", isDirectory: true)
        try fileManager.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: staging) }
        let trimmed = staging.appendingPathComponent("trim.mp4")
        try await VideoWriter.write(clip: clip, range: selection, crop: crop, to: trimmed) { value in
            await progress(value * 0.8)
        }

        let pair = staging.appendingPathComponent("pair", isDirectory: true)
        try fileManager.createDirectory(at: pair, withIntermediateDirectories: false)
        let basename = name + "-Live"
        try await writePair(from: trimmed, coverOffset: cover - selection.lowerBound,
                            in: pair, basename: basename, progress: progress)

        return try moveExportToAvailableName(pair, in: directory, basename: basename)
    }

    static func saveToPhotos(
        clip: Clip, range: ClosedRange<Double>, playhead: Double, crop: VideoCrop?,
        name: String, progress: @escaping @Sendable (Double) async -> Void
    ) async throws {
        try Task.checkCancellation()
        var status = PHPhotoLibrary.authorizationStatus(for: .addOnly)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .addOnly)
        }
        try Task.checkCancellation()
        guard status == .authorized || status == .limited else {
            throw MediaProblem(message: "请在「系统设置 → 隐私与安全性 → 照片」允许框影 GIF 添加照片，或选择导出为文件。")
        }

        let fileManager = FileManager.default
        let temporary = fileManager.temporaryDirectory
            .appendingPathComponent("KuangYing-live-photos-\(UUID())", isDirectory: true)
        try fileManager.createDirectory(at: temporary, withIntermediateDirectories: false)
        defer { try? fileManager.removeItem(at: temporary) }
        let pair = try await write(clip: clip, range: range, playhead: playhead, crop: crop,
                                   in: temporary, name: name) { value in
            await progress(value * 0.95)
        }
        let basename = name + "-Live"
        let cover = pair.appendingPathComponent(basename + ".jpg")
        let motion = pair.appendingPathComponent(basename + ".mov")
        await progress(0.97)
        try Task.checkCancellation()
        try await PHPhotoLibrary.shared().performChanges {
            let asset = PHAssetCreationRequest.forAsset()
            asset.addResource(with: .photo, fileURL: cover, options: nil)
            asset.addResource(with: .pairedVideo, fileURL: motion, options: nil)
        }
        await progress(1)
    }

    private static func coverTime(in range: ClosedRange<Double>, playhead: Double) -> Double {
        range.contains(playhead) ? playhead : range.lowerBound + (range.upperBound - range.lowerBound) / 2
    }

    private static func writePair(
        from trimmed: URL, coverOffset: Double, in directory: URL, basename: String,
        progress: @Sendable (Double) async -> Void
    ) async throws {
        try Task.checkCancellation()
        let rendered = try await Clip.load(trimmed)
        let tick = CMTime(value: 1, timescale: mediaTimescale)
        let endTime = rendered.time(rendered.duration)
        let requested = min(endTime - tick, rendered.time(coverOffset))
        let generator = rendered.imageGenerator(maximumSize: rendered.size, tolerance: 0)
        let (image, frameTime) = try await generator.image(at: requested)
        let markerStart = min(max(.zero, frameTime), endTime - tick)
        let markerDuration = min(CMTime(value: 1, timescale: 30), endTime - markerStart)
        let markerRange = CMTimeRange(start: markerStart, duration: markerDuration)
        let identifier = UUID().uuidString

        try writeCover(image, identifier: identifier, to: directory.appendingPathComponent(basename + ".jpg"))
        await progress(0.85)
        try await writeMotion(from: trimmed, to: directory.appendingPathComponent(basename + ".mov"),
                              identifier: identifier, markerRange: markerRange, endTime: endTime)
    }

    private static func writeCover(_ image: CGImage, identifier: String, to url: URL) throws {
        guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil) else {
            throw MediaProblem(message: "无法创建 Live Photo 封面。")
        }
        // Apple MakerNote tag 17 pairs the still image with the movie's content identifier.
        let properties = [kCGImagePropertyMakerAppleDictionary: ["17": identifier],
                          kCGImageDestinationLossyCompressionQuality: 0.94] as [CFString: Any]
        CGImageDestinationAddImage(destination, image, properties as CFDictionary)
        guard CGImageDestinationFinalize(destination) else {
            throw MediaProblem(message: "Live Photo 封面写入失败。")
        }
    }

    private static func writeMotion(
        from source: URL, to output: URL, identifier: String, markerRange: CMTimeRange, endTime: CMTime
    ) async throws {
        let asset = AVURLAsset(url: source)
        let reader = try AVAssetReader(asset: asset)
        let writer = try AVAssetWriter(outputURL: output, fileType: .mov)
        let id = AVMutableMetadataItem()
        id.identifier = .quickTimeMetadataContentIdentifier
        id.dataType = kCMMetadataBaseDataType_UTF8 as String
        id.value = identifier as NSString
        writer.metadata = [id]

        guard let video = try await asset.loadTracks(withMediaType: .video).first else {
            throw MediaProblem(message: "剪辑里没有可用于 Live Photo 的画面。")
        }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        var tracks: [(input: AVAssetWriterInput, output: AVAssetReaderTrackOutput)] = []
        for track in [video] + audio {
            let format = try await track.load(.formatDescriptions).first
            let input = AVAssetWriterInput(mediaType: track.mediaType, outputSettings: nil, sourceFormatHint: format)
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            output.alwaysCopiesSampleData = false
            if track.mediaType == .video { input.transform = try await track.load(.preferredTransform) }
            guard reader.canAdd(output), writer.canAdd(input) else {
                throw MediaProblem(message: "无法写入 Live Photo 的视频或音轨。")
            }
            reader.add(output)
            writer.add(input)
            tracks.append((input, output))
        }

        var description: CMFormatDescription?
        let specification = [kCMMetadataFormatDescriptionMetadataSpecificationKey_Identifier: stillImageTime.rawValue,
                             kCMMetadataFormatDescriptionMetadataSpecificationKey_DataType: kCMMetadataBaseDataType_SInt8 as String]
        let result = CMMetadataFormatDescriptionCreateWithMetadataSpecifications(
            allocator: kCFAllocatorDefault, metadataType: kCMMetadataFormatType_Boxed,
            metadataSpecifications: [specification] as CFArray, formatDescriptionOut: &description
        )
        guard result == noErr, let description else { throw MediaProblem(message: "无法创建 Live Photo 封面时间标记。") }
        let metadata = AVAssetWriterInput(mediaType: .metadata, outputSettings: nil, sourceFormatHint: description)
        let adaptor = AVAssetWriterInputMetadataAdaptor(assetWriterInput: metadata)
        guard writer.canAdd(metadata) else { throw MediaProblem(message: "无法写入 Live Photo 的配对信息。") }
        writer.add(metadata)
        let videoInput = tracks[0].input
        let association = AVAssetTrack.AssociationType.metadataReferent.rawValue
        if metadata.canAddTrackAssociation(withTrackOf: videoInput, type: association) {
            metadata.addTrackAssociation(withTrackOf: videoInput, type: association)
        }

        defer {
            if reader.status == .reading { reader.cancelReading() }
            if writer.status == .writing { writer.cancelWriting() }
        }
        try Task.checkCancellation()
        let failure = MediaProblem(message: "Live Photo 的动态画面写入失败。")
        guard reader.startReading(), writer.startWriting() else { throw reader.error ?? writer.error ?? failure }
        writer.startSession(atSourceTime: .zero)
        let marker = AVMutableMetadataItem()
        marker.identifier = stillImageTime
        marker.dataType = kCMMetadataBaseDataType_SInt8 as String
        marker.value = NSNumber(value: Int8(-1))
        guard adaptor.append(AVTimedMetadataGroup(items: [marker], timeRange: markerRange)) else {
            throw writer.error ?? failure
        }
        metadata.markAsFinished()

        // Feed both tracks as each input becomes ready so interleaving does not stall either one.
        while !tracks.isEmpty {
            try Task.checkCancellation()
            guard writer.status == .writing, reader.status != .failed else { throw reader.error ?? writer.error ?? failure }
            var advanced = false
            for index in tracks.indices.reversed() {
                let track = tracks[index]
                guard track.input.isReadyForMoreMediaData else { continue }
                if let sample = track.output.copyNextSampleBuffer() {
                    guard track.input.append(sample) else { throw writer.error ?? failure }
                } else {
                    track.input.markAsFinished()
                    tracks.remove(at: index)
                }
                advanced = true
            }
            if !advanced { try await Task.sleep(for: .milliseconds(4)) }
        }
        guard reader.status != .failed else { throw reader.error ?? failure }
        writer.endSession(atSourceTime: endTime)
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? failure }
    }
}
