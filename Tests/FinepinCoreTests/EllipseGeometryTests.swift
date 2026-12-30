import CoreGraphics
import Testing
@testable import FinepinCore

struct EllipseGeometryTests {
    let oval = EllipseGeometry(bounds: CGRect(x: 10, y: 20, width: 240, height: 80))

    @Test func hollowInteriorAndCornersAreOutsideTheStroke() {
        #expect(!oval.hits(CGPoint(x: 130, y: 60), radius: 39.99))
        #expect(oval.hits(CGPoint(x: 130, y: 60), radius: 40))
        #expect(!oval.hits(CGPoint(x: 10, y: 20), radius: 4))
        #expect(oval.hits(CGPoint(x: 130, y: 16), radius: 4))
        #expect(!oval.hits(CGPoint(x: 130, y: 15.99), radius: 4))
        #expect(oval.hits(CGPoint(x: 14, y: 60), radius: 4))
        #expect(!oval.hits(CGPoint(x: 14.01, y: 60), radius: 4))
    }

    @Test func obliqueNormalDistancesIncludeBothInnerAndOuterBoundary() {
        for size in [CGSize(width: 240, height: 80), CGSize(width: 80, height: 240), CGSize(width: 80, height: 80)] {
            let ellipse = EllipseGeometry(bounds: CGRect(origin: .zero, size: size))
            let a = size.width / 2
            let b = size.height / 2
            for x: CGFloat in [-0.8, 0.8] {
                for y: CGFloat in [-0.6, 0.6] {
                    let length = hypot(x / a, y / b)
                    func point(_ offset: CGFloat) -> CGPoint {
                        CGPoint(x: a + a * x + offset * x / a / length, y: b + b * y + offset * y / b / length)
                    }
                    for offset: CGFloat in [-10, -4, 4, 10] {
                        #expect(ellipse.hits(point(offset), radius: abs(offset)))
                        #expect(!ellipse.hits(point(offset), radius: abs(offset) - 0.01))
                    }
                }
            }
        }
    }

    @Test func croppedSelectionRequiresVisibleStrokeArea() {
        #expect(oval.hidden(in: CGRect(x: 0, y: 0, width: 42, height: 25), width: 4))
        #expect(!oval.hidden(in: CGRect(x: 0, y: 0, width: 42, height: 25), width: 20))
        #expect(oval.hidden(in: CGRect(x: 80, y: 30, width: 100, height: 60), width: 4))
        #expect(!oval.hidden(in: CGRect(x: 80, y: 30, width: 100, height: 60), width: 20))
        #expect(!oval.hidden(in: CGRect(x: 0, y: 55, width: 30, height: 10), width: 1))
        #expect(oval.hidden(in: CGRect(x: 80, y: 0, width: 100, height: 18), width: 4))
        #expect(!oval.hidden(in: CGRect(x: 80, y: 0, width: 100, height: 18.1), width: 4))
        #expect(!oval.hidden(in: CGRect(x: 120, y: 50, width: 20, height: 20), width: 9999))
    }
}
