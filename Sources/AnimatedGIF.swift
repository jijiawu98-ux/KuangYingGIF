import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

struct AnimatedGIF: Sendable {
    let size: CGSize
    let frameStarts: [Double]
    let duration: Double
    let loopCount: Int?
    private let decoder: Decoder

    init(url: URL) throws {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              CGImageSourceGetType(source) as String? == UTType.gif.identifier,
              let properties = CGImageSourceCopyProperties(source, nil) as? [String: Any],
              let info = properties[kCGImagePropertyGIFDictionary as String] as? [String: Any],
              let width = info[kCGImagePropertyGIFCanvasPixelWidth as String] as? Int,
              let height = info[kCGImagePropertyGIFCanvasPixelHeight as String] as? Int,
              width > 0, height > 0, width * height <= 24_000_000 else {
            throw MediaProblem(message: "无法读取 GIF，或画面太大。")
        }
        let count = CGImageSourceGetCount(source)
        guard count > 0, CGImageSourceGetStatus(source) == .statusComplete else {
            throw MediaProblem(message: "GIF 文件不完整。")
        }

        let frameInfo = info[kCGImagePropertyGIFFrameInfoArray as String] as? [[String: Any]]
        var starts: [Double] = []
        var centiseconds = 0
        starts.reserveCapacity(count)
        for index in 0..<count {
            try Task.checkCancellation()
            starts.append(Double(centiseconds) / 100)
            let properties: [String: Any]?
            if let frameInfo, frameInfo.indices.contains(index) {
                properties = frameInfo[index]
            } else {
                let frame = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [String: Any]
                properties = frame?[kCGImagePropertyGIFDictionary as String] as? [String: Any]
            }
            let delay = properties?[kCGImagePropertyGIFUnclampedDelayTime as String] as? Double
                ?? properties?[kCGImagePropertyGIFDelayTime as String] as? Double ?? 0.1
            let ticks = delay.isFinite ? Int((min(655.35, max(0, delay)) * 100).rounded()) : 0
            centiseconds += ticks > 0 ? ticks : 10
        }
        size = CGSize(width: width, height: height)
        frameStarts = starts
        duration = Double(centiseconds) / 100
        loopCount = info[kCGImagePropertyGIFLoopCount as String] as? Int
        decoder = Decoder(source: source)
    }

    func index(at time: Double) -> Int {
        var lower = 0
        var upper = frameStarts.count
        while lower < upper {
            let middle = lower + (upper - lower) / 2
            if frameStarts[middle] <= time {
                lower = middle + 1
            } else {
                upper = middle
            }
        }
        return max(0, lower - 1)
    }

    func image(at index: Int, maximumSize: CGSize) async throws -> CGImage {
        let scale = min(1, maximumSize.width / size.width, maximumSize.height / size.height)
        let limit = max(1, Int(ceil(max(size.width, size.height) * scale)))
        return try await decoder.image(at: index, limit: limit, originalEdge: Int(max(size.width, size.height)))
    }

    private actor Decoder {
        let source: CGImageSource

        init(source: CGImageSource) { self.source = source }

        func image(at index: Int, limit: Int, originalEdge: Int) throws -> CGImage {
            try Task.checkCancellation()
            let image: CGImage?
            if limit < originalEdge {
                image = CGImageSourceCreateThumbnailAtIndex(source, index, [
                    kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceThumbnailMaxPixelSize: limit,
                    kCGImageSourceShouldCache: false
                ] as CFDictionary)
            } else {
                image = CGImageSourceCreateImageAtIndex(source, index, [kCGImageSourceShouldCache: false] as CFDictionary)
            }
            guard let image else { throw MediaProblem(message: "GIF 的第 \(index + 1) 帧无法读取。") }
            return image
        }
    }
}
