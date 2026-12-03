import AppKit
import AVFoundation
import ImageIO
import Photos

@main
struct LivePhotoCheck {
    static func main() async {
        do {
            guard CommandLine.arguments.count == 3 else {
                throw MediaProblem(message: "用法：LivePhotoCheck <带声音的竖屏测试视频> <输出目录>")
            }
            let clip = try await Clip.load(URL(fileURLWithPath: CommandLine.arguments[1]))
            let directory = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
            let crop = VideoCrop(rect: CGRect(x: 0.1, y: 0.2, width: 0.6, height: 0.5))
            let originalSound = LivePhotoWriter.Options(coverTime: 4.35)
            let firstPreview = try await LivePhotoWriter.prepare(clip: clip, range: 2...8, options: originalSound,
                                                                 crop: crop, name: "测试") { _ in }
            let first = try await firstPreview.save(in: directory)
            try await verify(first, size: CGSize(width: 108, height: 160), duration: 3, markerTime: 1.5)
            let estimate = try await LivePhotoWriter.estimateSize(clip: clip, range: 2...8, options: originalSound, crop: crop)
            try verifyMatchesPreview(first, preview: firstPreview)
            guard firstPreview.hasSound, abs(Double(estimate) / Double(firstPreview.bytes) - 1) < 0.06 else {
                throw MediaProblem(message: "Live Photo 合计大小估算偏差过大。")
            }
            print("PASS: Live Photo 预计 \(estimate) B，JPG 和 MOV 实测合计 \(firstPreview.bytes) B。")

            let square = VideoCrop(rect: CGRect(x: 0, y: 0, width: 1, height: 1), ratio: .square)
            let lastFrame = LivePhotoWriter.Options(coverTime: 4)
            let secondPreview = try await LivePhotoWriter.prepare(clip: clip, range: 3...4, options: lastFrame,
                                                                  crop: square, name: "测试") { _ in }
            let second = try await secondPreview.save(in: directory)
            try await verify(second, size: CGSize(width: 180, height: 180), duration: 1, markerTime: 0.97)
            let encoded = try await VideoWriter.encodeEstimate(clip: clip, range: 3...4, crop: square)
            let sharedEstimate = try await LivePhotoWriter.estimateSize(clip: clip, range: 3...4, options: lastFrame,
                                                                      crop: square, using: encoded)
            try verifyMatchesPreview(second, preview: secondPreview)
            guard abs(Double(sharedEstimate) / Double(secondPreview.bytes) - 1) < 0.06 else {
                throw MediaProblem(message: "共用 MP4 的 Live Photo 估算偏差过大。")
            }
            print("PASS: 共用短 MP4，Live Photo 预计 \(sharedEstimate) B，实测 \(secondPreview.bytes) B。")
            guard first != second, FileManager.default.fileExists(atPath: first.path) else {
                throw MediaProblem(message: "重复导出没有保留上一份文件。")
            }

            let photo = VideoCrop(rect: CGRect(x: 0, y: 0, width: 1, height: 1), ratio: .photo)
            let muted = LivePhotoWriter.Options(coverTime: 4.6, includeSound: false)
            let silentPreview = try await LivePhotoWriter.prepare(clip: clip, range: 4...5, options: muted,
                                                                  crop: photo, name: "框影-手机验收") { _ in }
            let third = try await silentPreview.save(in: directory)
            try verifyMatchesPreview(third, preview: silentPreview)
            try await verify(third, size: CGSize(width: 180, height: 240), duration: 1, markerTime: 0.6, hasSound: false)
            guard !silentPreview.hasSound, silentPreview.size == CGSize(width: 180, height: 240),
                  abs(silentPreview.duration - 1) < 0.06 else {
                throw MediaProblem(message: "实况预览和静音成品不一致。")
            }
            print("PASS: 保留原声和静音均可配对；预览与实际保存的 JPG 和 MOV 逐字节相同。")
        } catch {
            fputs("FAIL: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func verifyMatchesPreview(_ directory: URL, preview: LivePhotoWriter.Prepared) throws {
        var total = 0
        for source in [preview.coverURL, preview.motionURL] {
            let copy = directory.appendingPathComponent(source.lastPathComponent)
            let data = try Data(contentsOf: copy)
            guard data == (try Data(contentsOf: source)) else {
                throw MediaProblem(message: "保存的实况和成品预览不同。")
            }
            total += data.count
        }
        guard total == preview.bytes else { throw MediaProblem(message: "成品预览大小有误。") }
    }

    private static func verify(
        _ directory: URL, size: CGSize, duration: Double, markerTime: Double, hasSound: Bool = true
    ) async throws {
        let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        guard files.count == 2, let jpg = files.first(where: { $0.pathExtension == "jpg" }),
              let mov = files.first(where: { $0.pathExtension == "mov" }),
              let image = CGImageSourceCreateWithURL(jpg as CFURL, nil),
              let properties = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any],
              properties[kCGImagePropertyPixelWidth] as? Int == Int(size.width),
              properties[kCGImagePropertyPixelHeight] as? Int == Int(size.height),
              let maker = properties[kCGImagePropertyMakerAppleDictionary] as? [String: Any],
              let photoID = maker["17"] as? String else {
            throw MediaProblem(message: "导出的封面尺寸或配对标识有误。")
        }
        let clip = try await Clip.load(mov)
        let asset = AVURLAsset(url: mov)
        let metadata = try await asset.load(.metadata)
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let id = try await metadata.first(where: { $0.identifier == .quickTimeMetadataContentIdentifier })?.load(.stringValue)
        guard id == photoID, clip.size == size, abs(clip.duration - duration) < 0.06, audio.count == (hasSound ? 1 : 0),
              let track = try await asset.loadTracks(withMediaType: .metadata).first else {
            throw MediaProblem(message: "MOV 配对信息、尺寸、时长或音轨有误。")
        }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
        let adaptor = AVAssetReaderOutputMetadataAdaptor(assetReaderTrackOutput: output)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? MediaProblem(message: "无法读取封面标记。") }
        var time: Double?
        while let group = adaptor.nextTimedMetadataGroup() {
            if group.items.contains(where: { $0.identifier?.rawValue == "mdta/com.apple.quicktime.still-image-time" }) {
                time = group.timeRange.start.seconds
                break
            }
        }
        guard let time, abs(time - markerTime) < 0.10 else {
            throw MediaProblem(message: "封面时间有误：\(time.map { String($0) } ?? "缺失")。")
        }

        let resources: Set<PHAssetResourceType> = try await withCheckedThrowingContinuation { continuation in
            PHLivePhoto.request(withResourceFileURLs: [jpg, mov], placeholderImage: nil,
                                targetSize: .zero, contentMode: .aspectFit) { photo, info in
                guard info[PHLivePhotoInfoIsDegradedKey] as? Bool != true else { return }
                if let photo {
                    continuation.resume(returning: Set(PHAssetResource.assetResources(for: photo).map(\.type)))
                } else {
                    continuation.resume(throwing: (info[PHLivePhotoInfoErrorKey] as? Error)
                                        ?? MediaProblem(message: "PhotoKit 无法识别该文件对。"))
                }
            }
        }
        guard resources.contains(.photo), resources.contains(.pairedVideo) else {
            throw MediaProblem(message: "PhotoKit 未同时识别封面和动态画面。")
        }
        print("PASS: PhotoKit 加载 \(directory.lastPathComponent)，\(Int(size.width))×\(Int(size.height))，封面在 \(time) 秒。")
    }
}
