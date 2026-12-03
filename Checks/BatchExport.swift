import AVFoundation
import Photos

@main
struct BatchExportCheck {
    @MainActor
    static func main() async throws {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let destination = URL(fileURLWithPath: CommandLine.arguments[2], isDirectory: true)
        let studio = Studio()
        let original = try Data(contentsOf: source)
        let existing = destination.appendingPathComponent("回合-一.gif")
        let marker = Data("保留原文件".utf8)
        try marker.write(to: existing)
        precondition(studio.dropMedia([source]))
        try await waitUntil { studio.canEdit }

        studio.compression = .standard
        studio.maximumWidth = 96
        studio.setCropRatio(.square)
        studio.setUpper(0.8)
        studio.queueSelection()
        studio.queuedExports[0].name = "回合/一"

        studio.setUpper(2)
        studio.setLower(1)
        studio.setCrop(VideoCrop(rect: CGRect(x: 0, y: 0, width: 0.001, height: 0.001)))
        studio.queueSelection()
        studio.queuedExports[1].name = "一像素"
        studio.queuedExports[1].format = .video
        let failedID = studio.queuedExports[1].id

        studio.setUpper(4)
        studio.setLower(2)
        studio.setCrop(nil)
        studio.queueSelection()
        studio.queuedExports[2].name = "回合二"
        studio.queuedExports[2].format = .video

        studio.setUpper(5)
        studio.setLower(4)
        studio.setCropRatio(.photo)
        studio.seek(to: 4.4)
        studio.setLiveCover()
        studio.liveIncludesSound = false
        studio.seek(to: 4.9)
        precondition(studio.liveOptions.coverTime == 4.4)
        studio.queueSelection()
        studio.queuedExports[3].name = "回合三"
        studio.queuedExports[3].format = .livePhoto

        studio.setCrop(nil)
        studio.setUpper(6)
        studio.setLower(5)
        precondition(studio.liveCover == nil && studio.liveOptions.coverTime == 5)
        studio.liveIncludesSound = true
        studio.maximumWidth = 320
        studio.exportQueued(to: destination)
        try await waitUntil { studio.canEdit }
        precondition(studio.queuedExports.map(\.id) == [failedID])
        precondition(studio.problem?.contains("已导出 3 段，1 段仍在队列中") == true)
        let preserved = try Data(contentsOf: existing)
        precondition(preserved == marker, "批量导出覆盖了已有同名文件")

        let gif = try AnimatedGIF(url: destination.appendingPathComponent("回合-一-2.gif"))
        precondition(gif.size == CGSize(width: 96, height: 96) && gif.duration == 0.8)
        let video = try await Clip.load(destination.appendingPathComponent("回合二.mp4"))
        precondition(video.size == CGSize(width: 180, height: 320) && abs(video.duration - 2) < 0.1)
        let live = destination.appendingPathComponent("回合三-Live", isDirectory: true)
        let cover = live.appendingPathComponent("回合三-Live.jpg")
        let motion = live.appendingPathComponent("回合三-Live.mov")
        let movie = try await Clip.load(motion)
        let audio = try await AVURLAsset(url: motion).loadTracks(withMediaType: .audio)
        precondition(movie.size == CGSize(width: 180, height: 240) && audio.isEmpty)
        let resources: Set<PHAssetResourceType> = try await withCheckedThrowingContinuation { continuation in
            PHLivePhoto.request(withResourceFileURLs: [cover, motion], placeholderImage: nil,
                                targetSize: .zero, contentMode: .aspectFit) { photo, info in
                guard info[PHLivePhotoInfoIsDegradedKey] as? Bool != true else { return }
                if let photo {
                    continuation.resume(returning: Set(PHAssetResource.assetResources(for: photo).map(\.type)))
                } else {
                    continuation.resume(throwing: (info[PHLivePhotoInfoErrorKey] as? Error)
                                        ?? MediaProblem(message: "PhotoKit 无法识别批量导出的 Live Photo。"))
                }
            }
        }
        precondition(resources.contains(.photo) && resources.contains(.pairedVideo))
        print("PASS: 每段保留自己的设置，GIF、MP4 和 Live Photo 均已导出，已有同名文件保持原样。")

        studio.problem = nil
        studio.queuedExports[0].format = .gif
        studio.exportQueued(to: destination)
        try await waitUntil { studio.canEdit }
        precondition(studio.problem == nil && studio.queuedExports.isEmpty)
        precondition(FileManager.default.fileExists(atPath: destination.appendingPathComponent("一像素.gif").path))
        print("PASS: 失败的片段留在队列，改格式后可单独重试。")

        studio.queueSelection()
        studio.queuedExports[0].name = "取消测试"
        studio.exportQueued(to: destination)
        studio.cancelExport()
        try await waitUntil { studio.canEdit }
        precondition(studio.queuedExports.count == 1 && studio.problem == nil)
        let contents = try FileManager.default.contentsOfDirectory(atPath: destination.path)
        precondition(!contents.contains { $0.hasPrefix(".kuangying-") || $0.contains("取消测试") })
        let unmodified = try Data(contentsOf: source)
        precondition(unmodified == original)
        print("PASS: 取消后保留待导出片段，源视频保持原样，清除了本次临时文件。")

        let bytes = (0..<12).map { Data("并发片段 \($0)".utf8) }
        let names = try await withThrowingTaskGroup(of: URL.self) { group in
            for (index, data) in bytes.enumerated() {
                group.addTask {
                    let staging = destination.appendingPathComponent("并发样例-\(index).tmp")
                    try data.write(to: staging)
                    return try moveExportToAvailableName(staging, in: destination, basename: "并发片段", fileExtension: "gif")
                }
            }
            var results: [URL] = []
            for try await url in group { results.append(url) }
            return results
        }
        let payloads = try names.map { try Data(contentsOf: $0) }
        precondition(Set(names).count == bytes.count && Set(payloads) == Set(bytes))
        print("PASS: 12 个并发导出自动选出不同的文件名，所有内容都保留。")
    }

    @MainActor
    private static func waitUntil(_ condition: () -> Bool) async throws {
        let clock = ContinuousClock()
        let timeout = clock.now.advanced(by: .seconds(30))
        while !condition() {
            guard clock.now < timeout else { throw MediaProblem(message: "等待编辑器状态超时。") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}
