import AppKit
import ImageIO
import UniformTypeIdentifiers

@main
struct GIFEditingCheck {
    @MainActor
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let input = directory.appendingPathComponent("transparent.gif")
        // Four frames with unequal delays. The partial frames use restore-to-previous and restore-to-background.
        let fixture = """
        R0lGODlhDAAMAIEAAAAAAP8AAAD/AAAA/yH/C05FVFNDQVBFMi4wAwECAAAh+QQFBwAAACwAAAAADA
        AMAAACbQzDMARBEARBEAzDMARBEARBEAzDMARBEARBEAzDMARBEARBEARBEARBEARBEARBEARBEARB
        EARBEARBEARBEARBEARBEARBEARBEARBEARBEARBEARBEARBEARBEARBEARBEARBEARBEARBEAUAIf
        kEDRYAAAAsBAAEAAIAAgAAAgQURVEFACH5BAkMAAAALAYABgACAAIAAAIEHMdxBQAh+QQFBQAAACwI
        AAgAAgACAAACBBRFUQUAOw==
        """
        try Data(base64Encoded: fixture, options: .ignoreUnknownCharacters)!.write(to: input)
        let clip = try await Clip.load(input)
        guard let source = clip.gif else { throw MediaProblem(message: "未识别 GIF") }
        precondition(source.frameStarts == [0, 0.07, 0.29, 0.41] && clip.duration == 0.46)
        precondition(source.index(at: 0.069) == 0 && source.index(at: 0.07) == 1 && source.index(at: 0.46) == 3)
        let previewFrame = try await source.image(at: 1, maximumSize: CGSize(width: 6, height: 6))
        precondition(previewFrame.width == 6 && previewFrame.height == 6)
        precondition(pixels(previewFrame)[3] > 0 && pixels(previewFrame).suffix(4).last == 0)

        let unchanged = directory.appendingPathComponent("round-trip.gif")
        try await GIFWriter.write(clip: clip, range: 0...clip.duration, fps: 0, maximumWidth: 0, to: unchanged) { _ in }
        let result = try await Clip.load(unchanged).gif!
        precondition(result.frameStarts == source.frameStarts && result.duration == source.duration)
        precondition(result.loopCount == source.loopCount)
        for index in source.frameStarts.indices {
            let before = try await source.image(at: index, maximumSize: source.size)
            let after = try await result.image(at: index, maximumSize: result.size)
            precondition(pixels(before) == pixels(after), "透明 GIF 第 \(index + 1) 帧在重导出后变色或留有残影")
        }

        let crop = VideoCrop(rect: CGRect(x: 0.25, y: 0.25, width: 0.5, height: 0.5))
        let shortened = directory.appendingPathComponent("trimmed.gif")
        try await GIFWriter.write(clip: clip, range: 0.10...0.35, fps: 0, maximumWidth: 0,
                                  crop: crop, to: shortened) { _ in }
        let edited = try await Clip.load(shortened).gif!
        precondition(edited.size == CGSize(width: 6, height: 6))
        precondition(edited.frameStarts == [0, 0.19] && edited.duration == 0.25)

        let variants: [(GIFPlayback, [Int], [Double], Double)] = [
            (.init(direction: .reverse), [3, 2, 1, 0], [0, 0.05, 0.17, 0.39], 0.46),
            (.init(direction: .bounce, speed: .half), [0, 1, 2, 3, 2, 1], [0, 0.14, 0.58, 0.82, 0.92, 1.16], 1.60),
            (.init(speed: .double), [0, 1, 2, 3], [0, 0.04, 0.15, 0.21], 0.23)
        ]
        for (playback, order, starts, duration) in variants {
            let file = directory.appendingPathComponent("playback-\(playback.direction.rawValue)-\(playback.speed.rawValue).gif")
            try await GIFWriter.write(clip: clip, range: 0...clip.duration, fps: 0, maximumWidth: 0,
                                      playback: playback, to: file) { _ in }
            let rendered = try await Clip.load(file).gif!
            precondition(rendered.frameStarts == starts && rendered.duration == duration,
                         "GIF 播放效果的时长错误：\(rendered.frameStarts)，总长 \(rendered.duration)")
            for (index, original) in order.enumerated() {
                let before = try await source.image(at: original, maximumSize: source.size)
                let after = try await rendered.image(at: index, maximumSize: rendered.size)
                precondition(pixels(before) == pixels(after), "GIF 播放效果的帧顺序或透明度错误")
            }
            let estimate = try await GIFWriter.estimateSize(clip: clip, range: 0...clip.duration, fps: 0, maximumWidth: 0,
                                                             compression: .standard, playback: playback)
            precondition(estimate == (try? exportFileSize(file)))
        }

        let original = try Data(contentsOf: input)
        var longDelay = original
        let control = longDelay.range(of: Data([0x21, 0xf9, 4, 5, 7, 0, 0, 0]))!
        longDelay.replaceSubrange((control.lowerBound + 4)..<(control.lowerBound + 6), with: [0xff, 0xff])
        let held = directory.appendingPathComponent("held-frame.gif")
        try longDelay.write(to: held)
        let longClip = try await Clip.load(held)
        let slow = directory.appendingPathComponent("slow-frame.gif")
        try await GIFWriter.write(clip: longClip, range: 0...655.35, fps: 0, maximumWidth: 0,
                                  playback: .init(speed: .half), to: slow) { _ in }
        let slowed = try await Clip.load(slow).gif!
        precondition(slowed.frameStarts == [0, 655.35] && slowed.duration == 1310.7)
        print("PASS: 倒放、半速往返、两倍速、透明画面、超长延时和成品大小估算。")

        do {
            try await GIFWriter.write(clip: clip, range: 0...clip.duration, fps: 0, maximumWidth: 0, to: input) { _ in }
            preconditionFailure("导出成功覆盖了输入 GIF")
        } catch let error as MediaProblem {
            precondition(error.message.contains("保留原素材"))
        }
        let preserved = try Data(contentsOf: input)
        precondition(preserved == original)
        print("PASS: 部分帧合成、透明像素、不同帧时长、循环次数，以及首尾帧截短和裁剪。")

        let longStem = String(repeating: "猫", count: 83)
        let longInput = directory.appendingPathComponent(longStem + ".gif")
        try original.write(to: longInput)
        let longName = try await Clip.load(longInput)
        let prepared = try await GIFWriter.prepare(clip: longName, range: 0...longName.duration,
            settings: .manual(fps: 0, maximumWidth: 0, compression: .standard),
            crop: nil, name: longStem + "-编辑") { _ in }
        precondition(prepared.bytes > 0 && prepared.url.lastPathComponent.utf8.count <= 255)
        print("PASS: 接近文件名长度上限的素材也可以打开、编辑并生成 GIF。")

        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        try copyGIF(unchanged, to: pasteboard)
        let exported = try Data(contentsOf: unchanged)
        precondition(pasteboard.data(forType: .init(UTType.gif.identifier)) == exported)
        print("PASS: 剪贴板得到完整 GIF，与成品逐字节相同。")
    }

    private static func pixels(_ image: CGImage) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: image.width * image.height * 4)
        bytes.withUnsafeMutableBytes { buffer in
            let context = CGContext(data: buffer.baseAddress, width: image.width, height: image.height,
                                    bitsPerComponent: 8, bytesPerRow: image.width * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        }
        return bytes
    }
}
