import AVFoundation
import CoreGraphics

@main
struct BackdropCheck {
    @MainActor
    static func main() async throws {
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let clip = try await Clip.load(url)
        let item = AVPlayerItem(url: url)
        let player = AVPlayer(playerItem: item)
        let sampler = VideoBackdropSampler(item: item, clip: clip)
        defer { sampler.detach() }

        let red = try await sample(player: player, sampler: sampler, clip: clip, at: 1)
        let blue = try await sample(player: player, sampler: sampler, clip: clip, at: 5)
        precondition(red[0] > red[2] + 70 && blue[2] > blue[0] + 70)
        _ = try await sample(player: player, sampler: sampler, clip: clip, at: 7.6)
        player.play()
        defer { player.pause() }
        for _ in 0..<50 {
            if player.currentTime().seconds - clip.sourceStart >= 8.1,
               let green = pixel(sampler.image(at: player.currentTime())),
               green[1] > green[0] + 60 {
                print("PASS: 浮层暂停跳转红色 \(red) → 蓝色 \(blue)，连续播放后采样变为绿色 \(green)。")
                return
            }
            try await Task.sleep(for: .milliseconds(40))
        }
        throw MediaProblem(message: "连续播放时没有收到变化后的浮层帧")
    }

    @MainActor
    private static func sample(player: AVPlayer, sampler: VideoBackdropSampler,
                               clip: Clip, at seconds: Double) async throws -> [Int] {
        let time = clip.time(seconds)
        let succeeded = await player.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero)
        guard succeeded else { throw MediaProblem(message: "无法定位到测试画面") }

        for _ in 0..<40 {
            if let match = pixel(sampler.image(at: player.currentTime())) {
                return match
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw MediaProblem(message: "没有收到播放浮层的视频帧")
    }

    private static func pixel(_ image: CGImage?) -> [Int]? {
        guard let image, let pixel = image.cropping(to: CGRect(x: image.width / 2,
                                                               y: image.height - 3, width: 1, height: 1)) else {
            return nil
        }
        var rgba = [UInt8](repeating: 0, count: 4)
        return rgba.withUnsafeMutableBytes { bytes in
            let context = CGContext(data: bytes.baseAddress, width: 1, height: 1, bitsPerComponent: 8,
                                    bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
            context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return bytes.prefix(3).map(Int.init)
        }
    }
}
