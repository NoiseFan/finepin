import CoreGraphics
import Foundation

// Compile with WindowRecoveryPolicy.swift only. All pixels and counters
// are synthetic, including the controls for the original single-click case.
@main
enum WindowShiftVanishedSmoke {
    enum Failure: Error { case image }

    static func main() {
        var positives = 0, negatives = 0, failures = 0
        func check(_ label: String, _ accepted: Bool, expected: Bool = false) {
            if expected { positives += 1 } else { negatives += 1 }
            if accepted != expected {
                print("FAIL \(label) expected=\(expected) actual=\(accepted)")
                failures += 1
            }
        }

        let zero = [Int64](repeating: 0, count: 24)
        let one = [Int64](arrayLiteral: 1, 1) + [Int64](repeating: 0, count: 10)
        let directed = RecoveryTrigger.shiftVanished
        let single = RecoveryTrigger.postConfirm
        check("pid-only", directed.acceptsInput(zero), expected: true)
        check("single-click", single.acceptsInput(one + one), expected: true)
        check("global-click-in-shift", directed.acceptsInput(one + one))
        check("no-click-in-single", single.acceptsInput(zero))
        check("missing-source", directed.acceptsInput(Array(zero.prefix(12))))
        for index in zero.indices {
            for delta: Int64 in [-1, 1] {
                var other = zero
                other[index] = delta
                check("counter-\(index)-\(delta)", directed.acceptsInput(other))
            }
        }

        do {
            let selected: [RecoveryEdge] = [.selected, .selected]
            for front in [RecoveryEdge.dimmed, .hovered, .selected] {
                let image = try strip(front: front)
                let edges = try RecoveryEdge.read(image, requireMarker: true)
                check("selection-\(front)", edges == [.selected, front], expected: true)
                check("both-\(front)", edges == selected, expected: front == .selected)
            }
            for x in [20, 68, 119, 232, 278, 331] {
                let image = try strip(defect: CGPoint(x: x, y: 15))
                check("stroke-gap-\(x)", try RecoveryEdge.read(image, requireMarker: true) == selected)
            }
            for point in [CGPoint(x: 182, y: 6), CGPoint(x: 273, y: 2), CGPoint(x: 43, y: 2)] {
                let image = try strip(defect: point)
                check("marker-or-field-\(point)", try RecoveryEdge.read(image, requireMarker: true) == selected)
            }
            let image = try strip()
            check("two-not-hover", try RecoveryEdge.read(image) == [.hovered, .dimmed])
            check("two-not-grid", try RecoveryEdge.read(image, gridOnly: true) == [.clear, .clear])
        } catch {
            print("FAIL shift-strip fixture=\(error)")
            failures += 1
        }
        print("SHIFT_POLICY positives=\(positives) negatives=\(negatives) failures=\(failures)")
        if failures != 0 { exit(1) }
    }

    static func strip(front: RecoveryEdge = .selected, defect: CGPoint? = nil) throws -> CGImage {
        let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 368, height: 16, bitsPerComponent: 8,
                                      bytesPerRow: 368 * 4, space: space, bitmapInfo: format) else { throw Failure.image }
        func fill(_ rect: CGRect, _ r: CGFloat, _ g: CGFloat, _ b: CGFloat) {
            context.setFillColor(red: r, green: g, blue: b, alpha: 1)
            context.fill(rect)
        }
        fill(CGRect(x: 0, y: 0, width: 144, height: 16), 0, 0, 1)
        fill(CGRect(x: 144, y: 0, width: 224, height: 16), 1, 0, 1)
        fill(CGRect(x: 180, y: 4, width: 24, height: 8), 0, 1, 1)
        fill(CGRect(x: 0, y: 0, width: 224, height: 1), 0.2, 0.8, 0.3)
        if front == .dimmed {
            fill(CGRect(x: 224, y: 0, width: 144, height: 16), 0.4, 0, 0.4)
        } else if front == .hovered {
            for x in stride(from: 144, to: 368, by: 10) {
                fill(CGRect(x: x, y: 0, width: 6, height: 1), 1, 0.8, 0)
            }
        } else {
            fill(CGRect(x: 144, y: 0, width: 224, height: 1), 0.2, 0.8, 0.3)
        }
        if let defect { fill(CGRect(x: defect.x, y: 15 - defect.y, width: 1, height: 1), 0, 0, 0) }
        guard let image = context.makeImage() else { throw Failure.image }
        return image
    }
}
