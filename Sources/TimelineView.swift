import AVFoundation
import SwiftUI

struct TimelineView: View {
    let clip: Clip
    let timeline: TimelineState
    @ObservedObject var studio: Studio
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var filmstrip: (request: Thumbnails, frames: [CGImage?])?
    private static let thumbnailCount = 8

    private struct Thumbnails: Hashable {
        let clipID: UUID
        let origin: Double
        let span: Double
    }

    private var thumbnails: Thumbnails {
        Thumbnails(clipID: clip.id, origin: timeline.origin, span: timeline.span)
    }

    var body: some View {
        VStack(spacing: 4) {
            GeometryReader { geometry in
                let width = max(1, geometry.size.width - 24)
                VStack(spacing: 3) {
                    ruler(width: width)
                    strip(width: width)
                }
                .padding(.horizontal, 12)
            }
            .frame(height: 76)

            if timeline.canZoomOut {
                Slider(
                    value: Binding(get: { timeline.origin }, set: studio.pan),
                    in: 0...timeline.panLimit
                )
                .accessibilityLabel("滚动时间轴")
                .help("左右滚动已放大的时间轴")
                .controlSize(.mini)
                .padding(.horizontal, 12)
                .transition(.opacity.combined(with: .offset(y: -4)))
            }
        }
        .animation(reduceMotion ? nil : .smooth(duration: 0.24), value: timeline.span)
        .task(id: thumbnails) {
            await updateFilmstrip(thumbnails)
        }
    }

    private func ruler(width: Double) -> some View {
        let step = timeline.tickStep(for: width)
        let first = Int(ceil(timeline.origin / step))
        let last = Int(floor((timeline.origin + timeline.span) / step))
        let ticks = first <= last ? Array(first...last) : []
        return ZStack(alignment: .topLeading) {
            ForEach(ticks, id: \.self) { index in
                let value = Double(index) * step
                let x = xPosition(value, width: width)
                Rectangle()
                    .fill(.secondary.opacity(0.4))
                    .frame(width: 1, height: 5)
                    .position(x: x, y: 15.5)
                if x >= 27 && x <= width - 27 || index == 0 {
                    Text(timeLabel(value, precise: step < 1))
                        .font(.system(size: 9, weight: .medium, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .position(x: max(25, x), y: 6)
                }
            }
        }
        .frame(width: width, height: 18)
        .accessibilityHidden(true)
    }

    private func strip(width: Double) -> some View {
        let start = xPosition(timeline.lower, width: width)
        let end = xPosition(timeline.upper, width: width)
        let cursor = xPosition(studio.position, width: width)
        let visibleStart = min(width, max(0, start))
        let visibleEnd = min(width, max(0, end))
        let frames = filmstrip?.request == thumbnails ? filmstrip?.frames : nil
        let count = Self.thumbnailCount
        let tile = (width - Double(count - 1)) / Double(count)
        return ZStack(alignment: .topLeading) {
            Color(red: 0.11, green: 0.13, blue: 0.16)
            HStack(spacing: 1) {
                ForEach(0..<count, id: \.self) { index in
                    if let frame = frames?[index] {
                        Image(decorative: frame, scale: 1)
                            .resizable()
                            .scaledToFill()
                            .frame(width: tile, height: 54)
                            .clipped()
                    } else {
                        Color.white.opacity(0.055).frame(width: tile, height: 54)
                    }
                }
            }
            .accessibilityHidden(true)
            Rectangle()
                .fill(.black.opacity(0.64))
                .frame(width: visibleStart)
            Rectangle()
                .fill(.black.opacity(0.64))
                .frame(width: width - visibleEnd)
                .offset(x: visibleEnd)
            if visibleEnd > visibleStart {
                Rectangle()
                    .strokeBorder(selectionColor.opacity(0.87), lineWidth: 1)
                    .frame(width: visibleEnd - visibleStart)
                    .offset(x: visibleStart)
            }
            if cursor >= 0, cursor <= width {
                Rectangle()
                    .fill(.white)
                    .frame(width: 1.5, height: 54)
                    .offset(x: cursor - 0.75)
                    .shadow(color: .black.opacity(0.8), radius: 2)
            }
            if let time = studio.liveCover {
                let x = xPosition(time, width: width)
                if (0...width).contains(x) {
                    Image(systemName: "photo.fill")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.black)
                        .padding(3)
                        .background(selectionColor, in: RoundedRectangle(cornerRadius: 3))
                        .position(x: min(width - 9, max(9, x)), y: 10)
                        .allowsHitTesting(false)
                        .accessibilityLabel("实况封面")
                        .accessibilityValue(timeLabel(time))
                }
            }
        }
        .frame(width: width, height: 54)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named("strip"))
            .onChanged { event in studio.seek(to: time(event.location.x, width: width)) })
        .accessibilityLabel("时间轴")
        .accessibilityValue(timeLabel(studio.position))
        .accessibilityAdjustableAction { direction in
            studio.seek(to: studio.position + (direction == .increment ? 0.1 : -0.1))
        }
        .overlay(alignment: .topLeading) {
            if start >= -0.01 && start <= width + 0.01 {
                handle(label: "入点", value: timeline.lower, width: width, setter: studio.setLower)
                    .offset(x: start - 10)
            }
        }
        .overlay(alignment: .topLeading) {
            if end >= -0.01 && end <= width + 0.01 {
                handle(label: "出点", value: timeline.upper, width: width, setter: studio.setUpper)
                    .offset(x: end - 10)
            }
        }
        .coordinateSpace(name: "strip")
    }

    private func handle(label: String, value: Double, width: Double, setter: @escaping (Double) -> Void) -> some View {
        RoundedRectangle(cornerRadius: 3)
            .fill(selectionColor)
            .frame(width: 10, height: 54)
            .overlay {
                Image(systemName: "line.3.horizontal")
                    .rotationEffect(.degrees(90))
                    .font(.system(size: 6, weight: .bold))
                    .foregroundStyle(.black.opacity(0.74))
            }
            .frame(width: 20, height: 54)
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named("strip"))
                .onChanged { event in setter(time(event.location.x, width: width)) })
            .accessibilityLabel(label)
            .accessibilityValue(timeLabel(value))
            .accessibilityAdjustableAction { direction in
                setter(value + (direction == .increment ? 0.1 : -0.1))
            }
            .help("拖动设置\(label)")
    }

    private func xPosition(_ time: Double, width: Double) -> Double {
        (time - timeline.origin) / timeline.span * width
    }

    private func time(_ x: Double, width: Double) -> Double {
        timeline.origin + min(1, max(0, x / width)) * timeline.span
    }

    private func updateFilmstrip(_ request: Thumbnails) async {
        do { try await Task.sleep(for: .milliseconds(160)) } catch { return }
        let count = Self.thumbnailCount
        let readFrame = clip.frameReader(maximumSize: CGSize(width: 180, height: 100), tolerance: 0.2)
        var frames: [CGImage?] = []
        for index in 0..<count {
            guard !Task.isCancelled else { return }
            let offset = request.origin + (Double(index) + 0.5) / Double(count) * request.span
            let image = try? await readFrame(offset)
            frames.append(image)
        }
        if !Task.isCancelled { filmstrip = (request, frames) }
    }
}
