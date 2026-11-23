import CoreGraphics

@main
struct CropDragCheck {
    static func main() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 120)
        let crop = CGRect(x: 20, y: 15, width: 80, height: 45)

        func drag(_ start: CGPoint, _ end: CGPoint, existing: CGRect? = nil) -> CGRect? {
            VideoCropDrag.selection(from: start, to: end, existing: existing, in: bounds)
        }

        precondition(drag(CGPoint(x: 18, y: 12), CGPoint(x: 220, y: 55))
                     == CGRect(x: 18, y: 12, width: 182, height: 43))
        precondition(drag(CGPoint(x: 18, y: 12), CGPoint(x: 20, y: 13)) == nil)
        precondition(drag(CGPoint(x: 60, y: 35), CGPoint(x: 350, y: 220), existing: crop)
                     == CGRect(x: 120, y: 75, width: 80, height: 45))
        precondition(drag(CGPoint(x: 60, y: 35), CGPoint(x: 40, y: 45), existing: crop)
                     == CGRect(x: 0, y: 25, width: 80, height: 45))
        precondition(drag(CGPoint(x: 22, y: 18), CGPoint(x: 12, y: 8), existing: crop)
                     == CGRect(x: 10, y: 5, width: 90, height: 55))
        precondition(drag(CGPoint(x: 20, y: 15), CGPoint(x: 160, y: 110), existing: crop)
                     == CGRect(x: 96, y: 56, width: 4, height: 4))
        precondition(drag(CGPoint(x: 100, y: 60), CGPoint(x: 260, y: 180), existing: crop)
                     == CGRect(x: 20, y: 15, width: 180, height: 105))
        precondition(drag(CGPoint(x: 125, y: 15), CGPoint(x: 185, y: 80), existing: crop)
                     == CGRect(x: 125, y: 15, width: 60, height: 65))
        precondition(drag(CGPoint(x: 1, y: 1), CGPoint(x: 31, y: 21), existing: bounds)
                     == CGRect(x: 30, y: 20, width: 170, height: 100))
        print("PASS: 新建、移动保持尺寸、四角缩放、边界限制、重画与全画面缩小。")
    }
}
