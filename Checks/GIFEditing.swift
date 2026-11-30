import Foundation
import ImageIO

@main
struct GIFEditingCheck {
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
        let original = try Data(contentsOf: input)
        do {
            try await GIFWriter.write(clip: clip, range: 0...clip.duration, fps: 0, maximumWidth: 0, to: input) { _ in }
            preconditionFailure("导出成功覆盖了输入 GIF")
        } catch let error as MediaProblem {
            precondition(error.message.contains("保留原素材"))
        }
        let preserved = try Data(contentsOf: input)
        precondition(preserved == original)
        print("PASS: 部分帧合成、透明像素、不同帧时长、循环次数，以及首尾帧截短和裁剪。")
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
