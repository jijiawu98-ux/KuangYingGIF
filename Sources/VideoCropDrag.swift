import CoreGraphics

enum CropRatio: String, CaseIterable, Hashable, Sendable {
    case free = "自由"
    case square = "1:1"
    case landscape = "16:9"
    case photo = "3:4"
    case portrait = "9:16"

    private var units: CGSize? {
        switch self {
        case .free: nil
        case .square: CGSize(width: 1, height: 1)
        case .landscape: CGSize(width: 16, height: 9)
        case .photo: CGSize(width: 3, height: 4)
        case .portrait: CGSize(width: 9, height: 16)
        }
    }

    var aspect: CGFloat? { units.map { $0.width / $0.height } }

    func pixelSize(fitting size: CGSize, alignment: Int = 1) -> CGSize? {
        guard let units else { return nil }
        let width = units.width * CGFloat(alignment)
        let height = units.height * CGFloat(alignment)
        let scale = (min(size.width / width, size.height / height) + 0.000_001).rounded(.down)
        guard scale >= 1 else { return nil }
        return CGSize(width: width * scale, height: height * scale)
    }
}

enum VideoCropDrag {
    private static let minimumSide: CGFloat = 4

    static func corners(of rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
    }

    static func selection(
        from start: CGPoint, to end: CGPoint, existing: CGRect?, in bounds: CGRect, aspect: CGFloat? = nil
    ) -> CGRect? {
        if let existing {
            let dx = end.x - start.x
            let dy = end.y - start.y
            let points = corners(of: existing)
            let radius = min(10, min(existing.width, existing.height) / 4)
            if let index = points.firstIndex(where: { abs(start.x - $0.x) <= radius && abs(start.y - $0.y) <= radius }) {
                let corner = points[index]
                let fixed = points[points.count - 1 - index]
                if let aspect {
                    let drag = CGPoint(x: corner.x + dx, y: corner.y + dy)
                    return lockedRectangle(anchor: fixed, drag: drag, toward: corner, aspect: aspect, in: bounds,
                                           minimumWidth: min(existing.width, max(minimumSide, minimumSide * aspect)))
                }
                let width = min(minimumSide, existing.width)
                let height = min(minimumSide, existing.height)
                let x = corner.x < fixed.x ? min(corner.x + dx, fixed.x - width) : max(corner.x + dx, fixed.x + width)
                let y = corner.y < fixed.y ? min(corner.y + dy, fixed.y - height) : max(corner.y + dy, fixed.y + height)
                let moved = CGPoint(x: min(bounds.maxX, max(bounds.minX, x)), y: min(bounds.maxY, max(bounds.minY, y)))
                return rectangle(between: fixed, and: moved)
            }
            if existing.contains(start) {
                let x = min(bounds.maxX - existing.width, max(bounds.minX, existing.minX + dx))
                let y = min(bounds.maxY - existing.height, max(bounds.minY, existing.minY + dy))
                return CGRect(origin: CGPoint(x: x, y: y), size: existing.size)
            }
        }

        let rect = aspect.map { lockedRectangle(anchor: start, drag: end, toward: end, aspect: $0, in: bounds) }
            ?? rectangle(between: start, and: end).intersection(bounds)
        guard !rect.isNull, rect.width >= minimumSide, rect.height >= minimumSide else { return nil }
        return rect
    }

    private static func lockedRectangle(
        anchor: CGPoint, drag: CGPoint, toward corner: CGPoint, aspect: CGFloat, in bounds: CGRect,
        minimumWidth: CGFloat = 0
    ) -> CGRect {
        let xDirection: CGFloat = corner.x < anchor.x ? -1 : 1
        let yDirection: CGFloat = corner.y < anchor.y ? -1 : 1
        let availableWidth = xDirection < 0 ? anchor.x - bounds.minX : bounds.maxX - anchor.x
        let availableHeight = yDirection < 0 ? anchor.y - bounds.minY : bounds.maxY - anchor.y
        let width = max((drag.x - anchor.x) * xDirection, (drag.y - anchor.y) * yDirection * aspect)
        let fitted = max(0, min(max(width, minimumWidth), availableWidth, availableHeight * aspect))
        let end = CGPoint(x: anchor.x + xDirection * fitted, y: anchor.y + yDirection * fitted / aspect)
        return rectangle(between: anchor, and: end)
    }

    private static func rectangle(between a: CGPoint, and b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}
