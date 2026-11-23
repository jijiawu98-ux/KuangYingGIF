import CoreGraphics

enum VideoCropDrag {
    private static let minimumSide: CGFloat = 4

    static func corners(of rect: CGRect) -> [CGPoint] {
        [CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
         CGPoint(x: rect.minX, y: rect.maxY), CGPoint(x: rect.maxX, y: rect.maxY)]
    }

    static func selection(from start: CGPoint, to end: CGPoint, existing: CGRect?, in bounds: CGRect) -> CGRect? {
        if let existing {
            let dx = end.x - start.x
            let dy = end.y - start.y
            let points = corners(of: existing)
            let radius = min(10, min(existing.width, existing.height) / 4)
            if let index = points.firstIndex(where: { abs(start.x - $0.x) <= radius && abs(start.y - $0.y) <= radius }) {
                let corner = points[index]
                let fixed = points[points.count - 1 - index]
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

        let rect = rectangle(between: start, and: end).intersection(bounds)
        guard !rect.isNull, rect.width >= minimumSide, rect.height >= minimumSide else { return nil }
        return rect
    }

    private static func rectangle(between a: CGPoint, and b: CGPoint) -> CGRect {
        CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }
}
