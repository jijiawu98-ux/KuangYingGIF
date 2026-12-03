import CoreGraphics

@main
struct CropDragCheck {
    static func main() {
        let bounds = CGRect(x: 0, y: 0, width: 200, height: 120)
        let crop = CGRect(x: 20, y: 15, width: 80, height: 45)

        func drag(_ start: CGPoint, _ end: CGPoint, existing: CGRect? = nil, ratio: CropRatio = .free) -> CGRect? {
            VideoCropDrag.selection(from: start, to: end, existing: existing, in: bounds, aspect: ratio.aspect)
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
        precondition(drag(CGPoint(x: 60, y: 35), CGPoint(x: 350, y: 220), existing: crop, ratio: .landscape)
                     == CGRect(x: 120, y: 75, width: 80, height: 45))
        precondition(drag(CGPoint(x: 20, y: 15), CGPoint(x: 4, y: 6), existing: crop, ratio: .landscape)
                     == CGRect(x: 4, y: 6, width: 96, height: 54))
        precondition(drag(CGPoint(x: 190, y: 100), CGPoint(x: -40, y: -100), ratio: .portrait)
                     == CGRect(x: 133.75, y: 0, width: 56.25, height: 100))
        precondition(CropRatio.landscape.pixelSize(fitting: CGSize(width: 191, height: 100), alignment: 2)
                     == CGSize(width: 160, height: 90))
        precondition(CropRatio.photo.pixelSize(fitting: CGSize(width: 180, height: 320), alignment: 2)
                     == CGSize(width: 180, height: 240))
        precondition(drag(CGPoint(x: 10, y: 20), CGPoint(x: 200, y: 120), ratio: .photo)
                     == CGRect(x: 10, y: 20, width: 75, height: 100))
        print("PASS: 自由和固定比例新建、移动、四角缩放及边界限制。")
    }
}
