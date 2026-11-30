import Foundation

struct TimelineState {
    let duration: Double
    private let minimumSelection: Double
    private(set) var lower: Double = 0
    private(set) var upper: Double
    private(set) var origin: Double = 0
    private(set) var span: Double

    init(duration: Double, minimumSelection: Double = 0.02) {
        self.duration = duration
        self.minimumSelection = min(duration, minimumSelection)
        upper = duration
        span = duration
    }

    var range: ClosedRange<Double> { lower...upper }
    var minimumSpan: Double { min(duration, 0.5) }
    var canZoomIn: Bool { span - minimumSpan > 0.000_001 }
    var canZoomOut: Bool { duration - span > 0.000_001 }
    var panLimit: Double { max(0, duration - span) }

    mutating func setLower(_ value: Double) {
        lower = min(max(0, value), upper - minimumSelection)
    }

    mutating func setUpper(_ value: Double) {
        upper = min(duration, max(value, lower + minimumSelection))
    }

    mutating func pan(to value: Double) {
        origin = min(max(value, 0), panLimit)
    }

    mutating func zoom(by factor: Double, around playhead: Double) {
        let center = origin + span / 2
        let anchor = (origin...(origin + span)).contains(playhead) ? playhead : center
        let proportion = (anchor - origin) / span
        span = min(duration, max(minimumSpan, span / factor))
        pan(to: anchor - proportion * span)
    }

    mutating func resetZoom() {
        span = duration
        origin = 0
    }

    func tickStep(for width: Double) -> Double {
        let target = max(0.02, span / max(2, width / 92))
        let scale = pow(10, floor(log10(target)))
        return ([1.0, 2, 5, 10].first { $0 * scale >= target } ?? 10) * scale
    }
}

func timeLabel(_ seconds: Double, precise: Bool = true) -> String {
    let centiseconds = Int((max(0, seconds) * 100).rounded())
    let minutes = centiseconds / 6000
    let second = centiseconds / 100 % 60
    if precise {
        return String(format: "%02d:%02d.%02d", minutes, second, centiseconds % 100)
    }
    return String(format: "%02d:%02d", minutes, second)
}
