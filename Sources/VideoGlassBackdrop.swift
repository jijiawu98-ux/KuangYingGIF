import AVFoundation
import CoreImage
import SwiftUI

@MainActor
final class VideoBackdropSampler {
    private let item: AVPlayerItem
    private let clip: Clip
    private let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
    ])
    private let context = CIContext(options: [.cacheIntermediates: false])

    init(item: AVPlayerItem, clip: Clip) {
        self.item = item
        self.clip = clip
        item.add(output)
    }

    func detach() { item.remove(output) }

    func image(at time: CMTime) -> CGImage? {
        guard time.isNumeric, output.hasNewPixelBuffer(forItemTime: time),
              let buffer = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) else { return nil }
        let raw = CIImage(cvPixelBuffer: buffer)
        let source = clip.encodedSize
        let oriented = CGRect(origin: .zero, size: source).applying(clip.preferredTransform)

        // AVFoundation describes the track from the top-left, while Core Image uses a bottom-left origin.
        let toTrack = CGAffineTransform(a: source.width / raw.extent.width, b: 0, c: 0,
                                       d: -source.height / raw.extent.height, tx: 0, ty: source.height)
        let fromTrack = CGAffineTransform(a: 1, b: 0, c: 0, d: -1,
                                         tx: -oriented.minX, ty: oriented.maxY)
        let scale = min(1, 440 / max(clip.size.width, clip.size.height))
        let transform = toTrack.concatenating(clip.preferredTransform).concatenating(fromTrack)
            .concatenating(CGAffineTransform(scaleX: scale, y: scale))
        let frame = raw.transformed(by: transform)
        return context.createCGImage(frame, from: frame.extent.integral, format: .RGBA8,
                                     colorSpace: CGColorSpace(name: CGColorSpace.sRGB))
    }
}

struct VideoGlassBackdrop: View {
    let player: AVPlayer
    let clip: Clip
    let visibleVideo: CGRect
    let glassRect: CGRect
    let crop: VideoCrop?
    @State private var frame: CGImage?

    var body: some View {
        ZStack {
            if let frame {
                Image(decorative: frame, scale: 1)
                    .resizable()
                    .frame(width: visibleVideo.width, height: visibleVideo.height)
                    .position(x: visibleVideo.midX - glassRect.minX, y: visibleVideo.midY - glassRect.minY)
                if let crop {
                    Canvas { context, size in
                        var mask = Path(CGRect(origin: .zero, size: size))
                        mask.addRect(crop.rect(in: visibleVideo.size).offsetBy(
                            dx: visibleVideo.minX - glassRect.minX, dy: visibleVideo.minY - glassRect.minY
                        ))
                        context.fill(mask, with: .color(.black.opacity(0.55)), style: FillStyle(eoFill: true))
                    }
                }
            }
        }
        .frame(width: glassRect.width, height: glassRect.height)
        .clipShape(Capsule())
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .task(id: clip.id) {
            frame = nil
            guard let item = player.currentItem else { return }
            let sampler = VideoBackdropSampler(item: item, clip: clip)
            defer { sampler.detach() }
            while !Task.isCancelled, player.currentItem === item {
                if let latest = sampler.image(at: player.currentTime()) { frame = latest }
                do {
                    try await Task.sleep(for: .milliseconds(player.rate == 0 ? 125 : 50))
                } catch {
                    return
                }
            }
        }
    }
}
