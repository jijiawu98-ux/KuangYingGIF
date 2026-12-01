import Foundation
import ImageIO
import UniformTypeIdentifiers

@main
struct GIFSamplingCheck {
    static func main() async throws {
        let directory = URL(fileURLWithPath: CommandLine.arguments[1], isDirectory: true)
        let compressor = URL(fileURLWithPath: CommandLine.arguments[2])
        let source = directory.appendingPathComponent("短暂运动.gif")
        try writeFixture(source)
        let clip = try await Clip.load(source)

        for duration in [12.0, 36.0] {
            let range = 0...duration
            let output = directory.appendingPathComponent("采样检验-\(Int(duration)).gif")
            let estimate = try await GIFWriter.estimateSize(clip: clip, range: range, fps: 0, maximumWidth: 0,
                                                             compression: .lossless, compressor: compressor)
            try await GIFWriter.write(clip: clip, range: range, fps: 0, maximumWidth: 0,
                                      compression: .lossless, to: output, compressor: compressor) { _ in }
            let actual = try exportFileSize(output)
            print("GIF \(Int(duration)) 秒，预计 \(estimate) B，实际 \(actual) B。")
            if duration == 12 {
                precondition(estimate == actual, "小样例应完整试编码")
            } else {
                precondition((0.5...1.7).contains(Double(estimate) / Double(actual)), "长样例漏估或过估短暂运动")
            }
        }
    }

    private static func writeFixture(_ url: URL) throws {
        let width = 160
        let height = 90
        let count = 360
        guard let writer = CGImageDestinationCreateWithURL(url as CFURL, UTType.gif.identifier as CFString, count, nil)
        else { throw MediaProblem(message: "无法生成大小估算样例") }
        var seed: UInt32 = 76_534
        for index in 0..<count {
            let data = NSMutableData(length: width * height * 4)!
            if (20..<45).contains(index) {
                let bytes = data.mutableBytes.assumingMemoryBound(to: UInt8.self)
                for offset in stride(from: 0, to: data.length, by: 4) {
                    seed = seed &* 1_664_525 &+ 1_013_904_223
                    bytes[offset] = UInt8(truncatingIfNeeded: seed >> 16)
                    bytes[offset + 1] = UInt8(truncatingIfNeeded: seed >> 8)
                    bytes[offset + 2] = UInt8(truncatingIfNeeded: seed >> 24)
                }
            }
            let context = CGContext(data: data.mutableBytes, width: width, height: height, bitsPerComponent: 8,
                                    bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
            CGImageDestinationAddImage(writer, context.makeImage()!, [
                kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFUnclampedDelayTime: 0.1]
            ] as CFDictionary)
        }
        guard CGImageDestinationFinalize(writer) else { throw MediaProblem(message: "大小估算样例写入失败") }
    }
}
