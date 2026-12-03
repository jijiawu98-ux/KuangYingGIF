import AppKit
import AVFoundation
import SwiftUI

struct LivePhotoPreviewSheet: View {
    let live: LivePhotoWriter.Prepared
    let save: () -> Void
    let saveToPhotos: () -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("实况预览").font(.headline)
                Spacer()
                Text("\(Int(live.size.width)) × \(Int(live.size.height)) · \(timeLabel(live.duration)) · \(gifSizeLabel(live.bytes))")
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                Label(live.hasSound ? "含原声" : "静音", systemImage: live.hasSound ? "speaker.wave.2" : "speaker.slash")
                    .foregroundStyle(.secondary)
            }
            ZStack {
                Color.black
                if let player {
                    VideoPreview(player: player).accessibilityLabel("实况动态画面")
                } else if let cover = NSImage(contentsOf: live.coverURL) {
                    Image(nsImage: cover).resizable().scaledToFit().accessibilityLabel("实况封面")
                }
            }
            .frame(width: 520, height: 320)
            .clipShape(RoundedRectangle(cornerRadius: 12))
            HStack {
                Button(action: togglePlayback) {
                    Label(player == nil ? "播放实况" : "查看封面", systemImage: player == nil ? "play.fill" : "photo")
                }
                Spacer()
                Button("关闭") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("保存文件…", action: save)
                Button("存入照片", action: saveToPhotos).buttonStyle(.borderedProminent)
            }
            Text("传到 iPhone 时，在 Mac「照片」中选中实况，再通过分享菜单隔空投送。")
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(20)
        .onReceive(NotificationCenter.default.publisher(for: AVPlayerItem.didPlayToEndTimeNotification)) { notice in
            guard let item = player?.currentItem, notice.object as? AVPlayerItem === item else { return }
            stopPlayback()
        }
        .onDisappear(perform: stopPlayback)
    }

    private func togglePlayback() {
        if player == nil {
            let playback = AVPlayer(url: live.motionURL)
            player = playback
            playback.play()
        } else {
            stopPlayback()
        }
    }

    private func stopPlayback() {
        player?.pause()
        player = nil
    }
}
