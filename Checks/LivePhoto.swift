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
            let first = try await LivePhotoWriter.write(clip: clip, range: 2...8, playhead: 4.35, crop: crop,
                                                        in: directory, name: "测试") { _ in }
            try await verify(first, size: CGSize(width: 108, height: 160), duration: 3, markerTime: 1.5)
            let estimate = try await LivePhotoWriter.estimateSize(clip: clip, range: 2...8, playhead: 4.35, crop: crop)
            let files = try FileManager.default.contentsOfDirectory(at: first, includingPropertiesForKeys: nil)
            let actual = try files.reduce(0) { try $0 + exportFileSize($1) }
            guard abs(Double(estimate) / Double(actual) - 1) < 0.06 else {
                throw MediaProblem(message: "Live Photo 合计大小估算偏差过大。")
            }
            print("PASS: Live Photo 预计 \(estimate) B，JPG 和 MOV 实测合计 \(actual) B。")

            let square = VideoCrop(rect: CGRect(x: 0, y: 0, width: 1, height: 1), ratio: .square)
            let second = try await LivePhotoWriter.write(clip: clip, range: 3...4, playhead: 4, crop: square,
                                                         in: directory, name: "测试") { _ in }
            try await verify(second, size: CGSize(width: 180, height: 180), duration: 1, markerTime: 0.97)
            let encoded = try await VideoWriter.encodeEstimate(clip: clip, range: 3...4, crop: square)
            let sharedEstimate = try await LivePhotoWriter.estimateSize(clip: clip, range: 3...4, playhead: 4,
                                                                      crop: square, using: encoded)
            let shortFiles = try FileManager.default.contentsOfDirectory(at: second, includingPropertiesForKeys: nil)
            let shortActual = try shortFiles.reduce(0) { try $0 + exportFileSize($1) }
            guard abs(Double(sharedEstimate) / Double(shortActual) - 1) < 0.06 else {
                throw MediaProblem(message: "共用 MP4 的 Live Photo 估算偏差过大。")
            }
            print("PASS: 共用短 MP4，Live Photo 预计 \(sharedEstimate) B，实测 \(shortActual) B。")
            guard first != second, FileManager.default.fileExists(atPath: first.path) else {
                throw MediaProblem(message: "重复导出没有保留上一份文件。")
            }
            print("PASS: PhotoKit 识别 3 秒竖屏裁剪和 1 秒方形裁剪，音轨、封面时间、配对标识和重复导出均正确。")
        } catch {
            fputs("FAIL: \(error)\n", stderr)
            exit(1)
        }
    }

    private static func verify(_ directory: URL, size: CGSize, duration: Double, markerTime: Double) async throws {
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
        guard id == photoID, clip.size == size, abs(clip.duration - duration) < 0.06, audio.count == 1,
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
