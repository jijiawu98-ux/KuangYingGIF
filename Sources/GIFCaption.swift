import CoreGraphics
import CoreText
import Foundation

struct GIFCaption: Hashable, Sendable {
    struct Layout {
        fileprivate let fill: CTLine
        fileprivate let stroke: CTLine?
        fileprivate let position: CGPoint

        func draw(in context: CGContext) {
            context.saveGState()
            context.textMatrix = .identity
            context.textPosition = position
            if let stroke {
                CTLineDraw(stroke, context)
                context.textPosition = position
            }
            CTLineDraw(fill, context)
            context.restoreGState()
        }
    }

    var text = ""
    var x = 0.5
    var y = 0.77
    var size = 0.10
    var outline = 0.08

    var hasText: Bool { !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    func layout(in canvas: CGSize) -> Layout? {
        let title = text.split(whereSeparator: \.isNewline).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        guard !title.isEmpty, canvas.width > 0, canvas.height > 0 else { return nil }
        let side = min(canvas.width, canvas.height)
        let margin = side * 0.04
        var fontSize = side * size
        var line = makeLine(title, fontSize: fontSize, stroke: false)
        var bounds = textBounds(line)
        let scale = min(1, (canvas.width - margin * 2) / max(1, bounds.width),
                        (canvas.height - margin * 2) / max(1, bounds.height))
        if scale < 1 {
            fontSize *= scale
            line = makeLine(title, fontSize: fontSize, stroke: false)
            bounds = textBounds(line)
        }
        let lineX = min(canvas.width - margin - bounds.width / 2, max(margin + bounds.width / 2, x * canvas.width))
        let lineY = min(canvas.height - margin - bounds.height / 2,
                        max(margin + bounds.height / 2, (1 - y) * canvas.height))
        let stroke = outline > 0 ? makeLine(title, fontSize: fontSize, stroke: true) : nil
        return Layout(fill: line, stroke: stroke, position: CGPoint(x: lineX - bounds.midX, y: lineY - bounds.midY))
    }

    private func textBounds(_ line: CTLine) -> CGRect {
        let glyphs = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
        if !glyphs.isEmpty { return glyphs }
        var ascent: CGFloat = 0
        var descent: CGFloat = 0
        let width = CTLineGetTypographicBounds(line, &ascent, &descent, nil)
        return CGRect(x: 0, y: -descent, width: width, height: ascent + descent)
    }

    private func makeLine(_ text: String, fontSize: CGFloat, stroke: Bool) -> CTLine {
        let font = CTFontCreateWithName("HelveticaNeue-Bold" as CFString, fontSize, nil)
        var attributes: [NSAttributedString.Key: Any] = [
            .init(kCTFontAttributeName as String): font,
            .init(kCTForegroundColorAttributeName as String): CGColor(gray: stroke ? 0 : 1, alpha: 1)
        ]
        if stroke {
            attributes[.init(kCTStrokeColorAttributeName as String)] = CGColor(gray: 0, alpha: 1)
            attributes[.init(kCTStrokeWidthAttributeName as String)] = -200 * outline
        }
        return CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    }
}
