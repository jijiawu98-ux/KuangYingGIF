import AVFoundation
import ImageIO

@main
struct Smoke {
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let video = directory.appendingPathComponent("时间轴测试.mp4")
        try await makeVideo(video)
        let clip = try await Clip.load(video)
        precondition(abs(clip.duration - 12) < 0.10)

        var timeline = TimelineState(duration: clip.duration)
        timeline.setLower(3)
        timeline.setUpper(5)
        timeline.zoom(by: 2, around: 4)
        precondition(timeline.range == 3...5)
        precondition(abs((4 - timeline.origin) / timeline.span - 4 / clip.duration) < 0.0001)
        timeline.pan(to: 100)
        precondition(abs(timeline.origin + timeline.span - clip.duration) < 0.0001)
        timeline.resetZoom()
        precondition(timeline.origin == 0 && timeline.span == clip.duration)

        let gif = directory.appendingPathComponent("trim.gif")
        try await GIFWriter.write(clip: clip, range: timeline.range, fps: 15, maximumWidth: 160, to: gif) { _ in }
        guard let result = CGImageSourceCreateWithURL(gif as CFURL, nil),
              let first = CGImageSourceCreateImageAtIndex(result, 0, nil),
              let last = CGImageSourceCreateImageAtIndex(result, 29, nil) else {
            throw MediaProblem(message: "导出的 GIF 无法解码")
        }
        precondition(CGImageSourceGetCount(result) == 30)
        precondition(first.width == 160 && first.height == 90)
        let firstRGB = sample(first)
        let lastRGB = sample(last)
        precondition(firstRGB[0] > firstRGB[2] + 60 && lastRGB[2] > lastRGB[0] + 60)
        let screenshot = directory.appendingPathComponent("screenshot.png")
        try writeScreenshot(first, to: screenshot)
        guard let png = CGImageSourceCreateWithURL(screenshot as CFURL, nil),
              let restored = CGImageSourceCreateImageAtIndex(png, 0, nil) else {
            throw MediaProblem(message: "截图 PNG 无法解码")
        }
        precondition(restored.width == 160 && restored.height == 90 && sample(restored) == firstRGB)
        let delay = (0..<30).reduce(0.0) { seconds, index in
            let properties = CGImageSourceCopyPropertiesAtIndex(result, index, nil) as? [String: Any]
            let gif = properties?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            return seconds + (gif?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double ?? 0)
        }
        precondition(abs(delay - 2) < 0.02)
        let captioned = directory.appendingPathComponent("加字.gif")
        let caption = GIFCaption(text: "打球", x: 0.5, y: 0.25, size: 0.25, outline: 0.08)
        try await GIFWriter.write(clip: clip, range: 3...3.06, fps: 15, maximumWidth: 160,
                                  caption: caption, to: captioned) { _ in }
        guard let captionGIF = CGImageSourceCreateWithURL(captioned as CFURL, nil),
              let captionFrame = CGImageSourceCreateImageAtIndex(captionGIF, 0, nil) else {
            throw MediaProblem(message: "加字的 GIF 无法读取。")
        }
        let whitePixels = (10...34).reduce(0) { count, y in
            count + (54...106).filter { x in
                sample(captionFrame, x: x, y: y).prefix(3).allSatisfy { $0 > 230 }
            }.count
        }
        precondition(whitePixels > 30, "中文文字应出现在指定位置")

        let crop = VideoCrop(rect: CGRect(x: 0.25, y: 0.5, width: 0.5, height: 0.25))
        let cropped = directory.appendingPathComponent("cropped.gif")
        try await GIFWriter.write(clip: clip, range: timeline.range, fps: 15, maximumWidth: 0,
                                  crop: crop, to: cropped) { _ in }
        guard let croppedGIF = CGImageSourceCreateWithURL(cropped as CFURL, nil),
              let croppedFrame = CGImageSourceCreateImageAtIndex(croppedGIF, 0, nil) else {
            throw MediaProblem(message: "裁剪后导出的 GIF 无法解码")
        }
        precondition(CGImageSourceGetCount(croppedGIF) == 30)
        precondition(croppedFrame.width == 160 && croppedFrame.height == 45)
        precondition(GIFWriter.outputSize(clip: clip, maximumWidth: 0, crop: crop) == CGSize(width: 160, height: 45))
        let croppedVideo = directory.appendingPathComponent("cropped.mp4")
        try await VideoWriter.write(clip: clip, range: timeline.range, crop: crop, to: croppedVideo) { _ in }
        let exported = try await Clip.load(croppedVideo)
        precondition(exported.size == CGSize(width: 160, height: 44))
        precondition(exported.size == VideoWriter.croppedRegion(crop, in: clip.size)?.size)
        let preview = try await clip.imageGenerator(maximumSize: clip.size, tolerance: 0)
            .image(at: clip.time(timeline.lower)).image
        let sourceRGB = sample(preview, x: 140, y: 125)
        let croppedRGB = sample(croppedFrame, x: 60, y: 35)
        precondition(zip(sourceRGB, croppedRGB).allSatisfy { abs($0 - $1) < 22 })
        let croppedEstimate = try await GIFWriter.estimateSize(
            clip: clip, range: timeline.range, fps: 15, maximumWidth: 0, compression: .standard, crop: crop
        )
        precondition(croppedEstimate == (try? Data(contentsOf: cropped).count))
        print("PASS: GIF 160 × 45、MP4 160 × 44，尺寸和显示值相同。GIF 保留 30 帧，验证裁剪取样像素及预估大小。")

        let portrait = VideoCrop(rect: CGRect(x: 0.1, y: 0.05, width: 0.8, height: 0.9), ratio: .portrait)
        let portraitVideo = directory.appendingPathComponent("竖屏裁剪.mp4")
        try await VideoWriter.write(clip: clip, range: timeline.range, crop: portrait, to: portraitVideo) { _ in }
        let loadedPortrait = try await Clip.load(portraitVideo)
        precondition(loadedPortrait.size == CGSize(width: 90, height: 160))
        let portraitGIF = directory.appendingPathComponent("竖屏倒放.gif")
        let reverse = GIFPlayback(direction: .reverse, speed: .double)
        try await GIFWriter.write(clip: clip, range: timeline.range, fps: 15, maximumWidth: 70,
                                  crop: portrait, playback: reverse, to: portraitGIF) { _ in }
        let reversed = try await Clip.load(portraitGIF).gif!
        let reversedStart = try await reversed.image(at: 0, maximumSize: reversed.size)
        let reversedEnd = try await reversed.image(at: reversed.frameStarts.count - 1, maximumSize: reversed.size)
        let startColor = sample(reversedStart)
        let endColor = sample(reversedEnd)
        precondition(reversed.size == CGSize(width: 63, height: 112) && reversed.duration == 1
                     && reversed.frameStarts.count == 15)
        precondition(startColor[2] > startColor[0] + 60 && endColor[0] > endColor[2] + 60)
        print("PASS: 9:16 MP4、限宽之后的 9:16 GIF，以及视频两倍速倒放。")

        if CommandLine.arguments.count > 2 {
            let compressor = URL(fileURLWithPath: CommandLine.arguments[2])
            let lossless = directory.appendingPathComponent("lossless.gif")
            let lossy = directory.appendingPathComponent("lossy.gif")
            try await GIFWriter.write(clip: clip, range: timeline.range, fps: 15, maximumWidth: 160,
                                      compression: .lossless, to: lossless, compressor: compressor) { _ in }
            try await GIFWriter.write(clip: clip, range: timeline.range, fps: 15, maximumWidth: 160,
                                      compression: .lossy, to: lossy, compressor: compressor) { _ in }
            let originalBytes = try Data(contentsOf: gif).count
            let losslessBytes = try Data(contentsOf: lossless).count
            let lossyBytes = try Data(contentsOf: lossy).count
            precondition(losslessBytes < originalBytes && lossyBytes < originalBytes)

            let shortEstimate = try await GIFWriter.estimateSize(
                clip: clip, range: timeline.range, fps: 15, maximumWidth: 160,
                compression: .lossless, compressor: compressor
            )
            precondition(shortEstimate == losslessBytes, "完整采样的估算和实测不一致")

            let fullRange = 0...clip.duration
            let longEstimate = try await GIFWriter.estimateSize(
                clip: clip, range: fullRange, fps: 15, maximumWidth: 160,
                compression: .lossy, compressor: compressor
            )
            let longGIF = directory.appendingPathComponent("long.gif")
            try await GIFWriter.write(clip: clip, range: fullRange, fps: 15, maximumWidth: 160,
                                      compression: .lossy, to: longGIF, compressor: compressor) { _ in }
            let actual = try Data(contentsOf: longGIF).count
            precondition(abs(Double(longEstimate) / Double(actual) - 1) < 0.35)
            print("PASS: 短选段预计与实测均为 \(shortEstimate) B，长选段预计 \(longEstimate) B，实测 \(actual) B。")

            let compare = Process()
            compare.executableURL = compressor.deletingLastPathComponent().appendingPathComponent("gifdiff")
            compare.arguments = [gif.path, lossless.path]
            try compare.run()
            compare.waitUntilExit()
            precondition(compare.terminationStatus == 0, "无损压缩改变了播放画面或时长")
            print("PASS: 标准 \(originalBytes) B，无损 \(losslessBytes) B，有损 \(lossyBytes) B；gifdiff 确认无损版画面与时长一致。")
            try await checkGIFSampling(in: directory, compressor: compressor)
            try await checkLimitedGIF(clip, crop: crop, in: directory, compressor: compressor)
            try await checkSharePresets(clip, in: directory, compressor: compressor)
            let prepared = try await GIFWriter.prepare(
                clip: clip, range: 3...5, settings: .limited(bytes: 900_000), crop: portrait, name: "往返",
                playback: .init(direction: .bounce, speed: .half), compressor: compressor
            ) { _ in }
            let timed = try await Clip.load(prepared.url).gif!
            precondition(prepared.bytes <= 900_000 && timed.size == prepared.size && timed.size.width * 16 == timed.size.height * 9)
            precondition(timed.duration == 7.87)
            print("PASS: 限大小导出保留 9:16 和半速往返时序。")
        }

        let original = try Data(contentsOf: gif)
        let signal = AsyncStream<Void>.makeStream()
        let export = Task {
            try await GIFWriter.write(clip: clip, range: 0...clip.duration, fps: 30, maximumWidth: 320, to: gif) { _ in
                signal.continuation.yield()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        var progress = signal.stream.makeAsyncIterator()
        _ = await progress.next()
        export.cancel()
        do {
            try await export.value
            preconditionFailure("取消后仍然覆盖了导出目标")
        } catch is CancellationError {}
        let preserved = try Data(contentsOf: gif)
        precondition(original == preserved)
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        precondition(!remaining.contains { $0.hasPrefix(".kuangying-") || $0.hasPrefix("..kuangying-") },
                     "取消 GIF 导出留下了临时文件")
        print("PASS: 12 秒视频、缩放和滚动边界、选段首尾帧、30 帧 / 160×90 / 2.00 秒 GIF、取消后保留原文件且无临时文件。")

        try await checkVideoExport(clip, in: directory)
    }

    private static func checkSharePresets(_ clip: Clip, in directory: URL, compressor: URL) async throws {
        let chat = try await GIFWriter.prepare(
            clip: clip, range: 3...5, settings: .limited(bytes: 2_000_000),
            crop: nil, name: "聊天动图", compressor: compressor
        ) { _ in }
        let chatImage = try AnimatedGIF(url: chat.url)
        precondition(chat.bytes <= 2_000_000 && chatImage.size == CGSize(width: 320, height: 180))
        precondition(chatImage.duration == 2)

        let sticker = try await GIFWriter.prepare(
            clip: clip, range: 3...5, settings: .limited(bytes: 900_000, canvas: .sticker),
            crop: nil, name: "添加表情", compressor: compressor
        ) { _ in }
        let stickerImage = try AnimatedGIF(url: sticker.url)
        precondition(sticker.bytes <= 900_000 && sticker.size == CGSize(width: 240, height: 240))
        precondition(stickerImage.size == sticker.size && stickerImage.duration == 2)
        let frame = try await stickerImage.image(at: 0, maximumSize: stickerImage.size)
        precondition(sample(frame, x: 120, y: 20).last == 0 && sample(frame, x: 120, y: 220).last == 0)
        precondition(sample(frame, x: 10, y: 120).last == 255 && sample(frame, x: 230, y: 120).last == 255)
        let output = directory.appendingPathComponent("透明画布表情.gif")
        try await sticker.save(to: output)
        precondition(sticker.bytes == (try? exportFileSize(output)))
        print("PASS: 聊天动图保留 16:9；添加表情保留完整画面、透明留边、240×240 和实际大小上限。")
    }

    private static func checkLimitedGIF(_ clip: Clip, crop: VideoCrop, in directory: URL, compressor: URL) async throws {
        let range = 0.0...clip.duration
        let baseline = try await GIFWriter.prepare(
            clip: clip, range: range, settings: .manual(fps: 15, maximumWidth: 0, compression: .lossless),
            crop: crop, name: "原画质", compressor: compressor
        ) { _ in }
        let limit = baseline.bytes / 2
        let gif = try await GIFWriter.prepare(
            clip: clip, range: range, settings: .limited(bytes: limit),
            crop: crop, name: "大小上限", compressor: compressor
        ) { _ in }
        precondition(gif.bytes <= limit && gif.bytes == (try? exportFileSize(gif.url)))
        guard let preview = CGImageSourceCreateWithURL(gif.url as CFURL, nil),
              let first = CGImageSourceCreateImageAtIndex(preview, 0, nil) else {
            throw MediaProblem(message: "限大小导出的 GIF 无法解码")
        }
        precondition(first.width == Int(gif.size.width) && first.height == Int(gif.size.height))
        let totalDelay = (0..<CGImageSourceGetCount(preview)).reduce(0.0) { seconds, index in
            let props = CGImageSourceCopyPropertiesAtIndex(preview, index, nil) as? [String: Any]
            let delays = props?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            return seconds + (delays?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double ?? 0)
        }
        precondition(abs(totalDelay - clip.duration) < 0.03)
        let saved = directory.appendingPathComponent("预览另存.gif")
        try await gif.save(to: saved)
        let savedData = try Data(contentsOf: saved)
        let previewData = try Data(contentsOf: gif.url)
        precondition(savedData == previewData)

        do {
            _ = try await GIFWriter.prepare(
                clip: clip, range: 0.0...0.2, settings: .limited(bytes: 1),
                crop: nil, name: "不可能的上限", compressor: compressor
            ) { _ in }
            preconditionFailure("超过文件大小上限仍成功")
        } catch let error as MediaProblem {
            precondition(error.message.contains("最低画质仍超过"))
        }
        print("PASS: 裁剪 GIF 从 \(baseline.bytes) B 压到 \(gif.bytes) B（上限 \(limit) B），预览与另存逐字节相同。")
    }

    private static func checkGIFSampling(in directory: URL, compressor: URL) async throws {
        let source = directory.appendingPathComponent("静止与换场.mov")
        try await makeVideo(source, stillScenes: true)
        let clip = try await Clip.load(source)
        for (name, range) in [("同一画面", 0.0...3.0), ("静止换场", 0...clip.duration)] {
            let output = directory.appendingPathComponent(name + ".gif")
            let estimate = try await GIFWriter.estimateSize(clip: clip, range: range, fps: 15, maximumWidth: 320,
                                                             compression: .lossless, compressor: compressor)
            try await GIFWriter.write(clip: clip, range: range, fps: 15, maximumWidth: 320, compression: .lossless,
                                      to: output, compressor: compressor) { _ in }
            let actual = try exportFileSize(output)
            precondition(abs(Double(estimate) / Double(actual) - 1) < 0.25, "\(name)的 GIF 预估偏差过大")
            print("PASS: \(name)的 GIF 预计 \(estimate) B，实测 \(actual) B。")
        }
    }

    private static func checkVideoExport(_ clip: Clip, in directory: URL) async throws {
        let sound = directory.appendingPathComponent("tone.m4a")
        let format = AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1)!
        let frames = AVAudioFrameCount((clip.duration * format.sampleRate).rounded(.up))
        let tone = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        tone.frameLength = frames
        let channel = tone.floatChannelData![0]
        for index in 0..<Int(frames) {
            channel[index] = 0.25 * Float(sin(2 * .pi * 440 * Double(index) / format.sampleRate))
        }
        let audioFile = try AVAudioFile(forWriting: sound, settings: [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: format.sampleRate,
            AVNumberOfChannelsKey: 1
        ])
        try audioFile.write(from: tone)
        audioFile.close()

        let sourceAsset = AVURLAsset(url: clip.url)
        let audioAsset = AVURLAsset(url: sound)
        let picture = try await sourceAsset.loadTracks(withMediaType: .video).first!
        let audio = try await audioAsset.loadTracks(withMediaType: .audio).first!
        let composition = AVMutableComposition()
        let pictureTrack = composition.addMutableTrack(withMediaType: .video, preferredTrackID: 0)!
        let audioTrack = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: 0)!
        let pictureRange = CMTimeRange(start: clip.time(0), end: clip.time(clip.duration))
        let audioRange = try await audio.load(.timeRange)
        for offset in [CMTime.zero, pictureRange.duration] {
            try pictureTrack.insertTimeRange(pictureRange, of: picture, at: offset)
            try audioTrack.insertTimeRange(audioRange, of: audio, at: offset)
        }
        pictureTrack.preferredTransform = CGAffineTransform(a: 0, b: 1, c: -1, d: 0, tx: clip.size.height, ty: 0)
        let fixture = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetPassthrough)!
        let input = directory.appendingPathComponent("带声音的竖屏原片.mov")
        try await fixture.export(to: input, as: .mov)
        withExtendedLifetime((sourceAsset, audioAsset)) {}
        let source = try await Clip.load(input)
        precondition(source.size == CGSize(width: 180, height: 320) && source.preferredTransform != .identity)

        let range = 3.0...5.0
        let trim = directory.appendingPathComponent("剪辑.mp4")
        let cropFile = directory.appendingPathComponent("剪辑与框选.mp4")
        let crop = VideoCrop(rect: CGRect(x: 0.1, y: 0.2, width: 0.6, height: 0.5))
        try await VideoWriter.write(clip: source, range: range, to: trim) { _ in }
        try await VideoWriter.write(clip: source, range: range, crop: crop, to: cropFile) { _ in }
        let estimate = try await VideoWriter.estimateSize(clip: source, range: range, crop: crop)
        let actual = try exportFileSize(cropFile)
        precondition(abs(Double(estimate) / Double(actual) - 1) < 0.06, "短视频估算偏差过大")

        let longRange = 0...source.duration
        let longFile = directory.appendingPathComponent("完整选段.mp4")
        let longEstimate = try await VideoWriter.estimateSize(clip: source, range: longRange, crop: nil)
        try await VideoWriter.write(clip: source, range: longRange, to: longFile) { _ in }
        let longActual = try exportFileSize(longFile)
        precondition(abs(Double(longEstimate) / Double(longActual) - 1) < 0.30, "长视频抽样估算偏差过大")
        print("PASS: MP4 短选段预计 \(estimate) B，实测 \(actual) B。长选段预计 \(longEstimate) B，实测 \(longActual) B。")

        for (url, expectedSize) in [(trim, source.size), (cropFile, CGSize(width: 108, height: 160))] {
            let result = try await Clip.load(url)
            let audioTracks = try await AVURLAsset(url: url).loadTracks(withMediaType: .audio)
            let audioDuration = try await audioTracks.first?.load(.timeRange).duration.seconds
            precondition(result.size == expectedSize && abs(result.duration - 2) < 0.06)
            precondition(audioTracks.count == 1 && abs((audioDuration ?? 0) - 2) < 0.10)
        }
        let result = try await Clip.load(cropFile)
        let originalFrame = try await source.imageGenerator(maximumSize: source.size, tolerance: 0)
            .image(at: source.time(range.lowerBound)).image
        let exportedFrame = try await result.imageGenerator(maximumSize: result.size, tolerance: 0)
            .image(at: result.time(0)).image
        let region = crop.rect(in: source.size).integral
        for (x, y) in [(20, 40), (80, 70), (15, 135)] {
            let original = sample(originalFrame, x: Int(region.minX) + x, y: Int(region.minY) + y)
            let exported = sample(exportedFrame, x: x, y: y)
            precondition(zip(original, exported).allSatisfy { abs($0 - $1) < 24 },
                         "竖屏裁剪像素不符：\(original) / \(exported)")
        }
        do {
            try await VideoWriter.write(clip: source, range: range, to: source.url) { _ in }
            preconditionFailure("剪辑覆盖了源文件")
        } catch let error as MediaProblem {
            precondition(error.message.contains("保留原素材"))
        }
        print("PASS: MP4 选段 2 秒并包含音频，竖屏方向和裁剪像素正确，保护原视频。")
    }

    private static func makeVideo(_ url: URL, stillScenes: Bool = false) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: stillScenes ? .mov : .mp4)
        let codec: AVVideoCodecType = stillScenes ? .proRes422 : .h264
        let writerInput = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: codec,
            AVVideoWidthKey: 320, AVVideoHeightKey: 180
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: writerInput, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 320, kCVPixelBufferHeightKey as String: 180
        ])
        writer.add(writerInput)
        guard writer.startWriting() else { throw writer.error ?? MediaProblem(message: "无法生成测试视频") }
        writer.startSession(atSourceTime: .zero)
        guard let pool = adaptor.pixelBufferPool else { throw MediaProblem(message: "无法创建测试帧") }
        for index in 0..<240 {
            while !writerInput.isReadyForMoreMediaData {
                guard writer.status == .writing else { throw writer.error ?? MediaProblem(message: "写入测试视频失败") }
                try await Task.sleep(for: .milliseconds(5))
            }
            var buffer: CVPixelBuffer?
            CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &buffer)
            guard let buffer else { throw MediaProblem(message: "无法分配测试帧") }
            drawFrame(buffer, index: stillScenes ? index / 80 * 80 : index)
            guard adaptor.append(buffer, withPresentationTime: CMTime(value: Int64(index), timescale: 20)) else {
                throw writer.error ?? MediaProblem(message: "写入测试帧失败")
            }
        }
        writerInput.markAsFinished()
        writer.endSession(atSourceTime: CMTime(value: 12, timescale: 1))
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? MediaProblem(message: "测试视频未完成") }
    }

    private static func drawFrame(_ buffer: CVPixelBuffer, index: Int) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: 320, height: 180,
                                bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                                space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGBitmapInfo.byteOrder32Little.rawValue
                                    | CGImageAlphaInfo.premultipliedFirst.rawValue)!
        let colors: [[CGFloat]] = [[0.83, 0.24, 0.19], [0.14, 0.25, 0.80], [0.12, 0.61, 0.53]]
        let color = colors[min(2, index / 80)]
        context.setFillColor(red: color[0], green: color[1], blue: color[2], alpha: 1)
        context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
        let space = CGColorSpaceCreateDeviceRGB()
        let gradient = CGGradient(colorsSpace: space, colors: [
            CGColor(red: 0.03, green: 0.24, blue: 0.19, alpha: 1),
            CGColor(red: 0.83, green: 0.45, blue: 0.68, alpha: 1),
            CGColor(red: 0.99, green: 0.97, blue: 0.42, alpha: 1)
        ] as CFArray, locations: nil)!
        context.saveGState()
        context.clip(to: CGRect(x: 12, y: 16, width: 296, height: 42))
        let phase = CGFloat(index % 13)
        context.drawLinearGradient(gradient, start: CGPoint(x: phase, y: 16),
                                   end: CGPoint(x: 290 + phase, y: 67),
                                   options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
        context.restoreGState()
        context.setFillColor(gray: 1, alpha: 0.7)
        context.fillEllipse(in: CGRect(x: 24 + index % 80 * 3, y: 70, width: 40, height: 40))
    }

    private static func sample(_ image: CGImage, x: Int = 0, y: Int = 0) -> [Int] {
        var pixel = [UInt8](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                    bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            let corner = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1))!
            context.draw(corner, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        }
        return pixel.map(Int.init)
    }
}
