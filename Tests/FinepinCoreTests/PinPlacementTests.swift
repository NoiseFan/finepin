import CoreGraphics
import Testing
@testable import FinepinCore

struct PinPlacementTests {
    let desktop = CGRect(x: -1440, y: 68, width: 1440, height: 800)
    let selection = CGRect(x: -900, y: 200, width: 200, height: 150)

    @Test func originalPointsAndUpperLeftAreIndependentOfPixelScale() {
        let pin = PinPlacement(selection: selection, visible: desktop)
        #expect(pin.frame == selection && pin.percent == 100)
        let oversized = CGRect(x: -1200, y: -200, width: 1600, height: 960)
        let fitted = PinPlacement(selection: oversized, visible: desktop)
        #expect(fitted.step == 8 && fitted.frame.size == CGSize(width: 1280, height: 768))
        #expect(desktop.contains(fitted.frame))
        let tall = PinPlacement(selection: CGRect(x: -1200, y: -250, width: 400, height: 1100), visible: desktop)
        #expect(tall.frame.origin.x == -1200 && tall.frame.maxY == 850)
        let low = PinPlacement(selection: CGRect(x: -1200, y: -300, width: 400, height: 1100), visible: desktop)
        #expect(low.frame.minY == 68 && low.frame.maxY == 838)
    }

    @Test func steppedZoomKeepsPointerAndPresetsKeepCenter() {
        var pin = PinPlacement(selection: selection, visible: desktop)
        let anchor = CGPoint(x: -850, y: 260)
        for step in [11, 12, 11, 10] {
            pin.zoom(to: step, anchor: anchor, in: desktop)
            #expect(pin.percent == step * 10)
            #expect(pin.frame.minX + pin.frame.width / 4 == anchor.x)
            #expect(pin.frame.minY + pin.frame.height * 0.4 == anchor.y)
        }
        let center = CGPoint(x: selection.midX, y: selection.midY)
        for step in [5, 10, 15] {
            pin.zoom(to: step, anchor: center, in: desktop)
            #expect(pin.frame.midX == center.x && pin.frame.midY == center.y)
            #expect(pin.percent == step * 10)
        }
        pin.zoom(to: 4, anchor: center, in: desktop, continuous: true)
        #expect(pin.percent == 100)
        pin.zoom(to: 5, anchor: center, in: desktop, continuous: true)
        #expect(pin.percent == 50)
        pin.zoom(to: 15, anchor: center, in: desktop, continuous: true)
        #expect(pin.percent == 100)
        pin.zoom(to: 11, anchor: center, in: desktop, continuous: true)
        #expect(pin.percent == 110)
    }

    @Test func zoomLimitsAndShortEdgeException() {
        var pin = PinPlacement(selection: CGRect(x: -1300, y: 80, width: 200, height: 55), visible: desktop)
        pin.zoom(to: -20, anchor: pin.frame.origin, in: desktop)
        #expect(pin.step == 3 && pin.frame.height == 16.5)
        pin.zoom(to: 500, anchor: pin.frame.origin, in: desktop)
        #expect(pin.step == 72 && desktop.contains(pin.frame))
        let thin = PinPlacement(selection: CGRect(x: -1440, y: 80, width: 1600, height: 12), visible: desktop)
        #expect(thin.limits(in: desktop) == 9...9)
        #expect(thin.frame.height < 12 && desktop.contains(thin.frame))
    }

    @Test func moveAcrossWorkspacesAndRestoreAtAClampedStep() {
        var pin = PinPlacement(selection: selection, visible: desktop)
        let other = CGRect(x: 0, y: -1000, width: 1024, height: 768)
        let anchor = CGPoint(x: 300, y: -700)
        pin.move(pointer: anchor, fraction: CGPoint(x: 0.25, y: 0.5), in: other)
        #expect(pin.frame.origin == CGPoint(x: 250, y: -775))
        pin.zoom(to: 15, anchor: anchor, in: other)
        let saved = pin
        pin.fit(in: other)
        #expect(pin == saved)
        let smaller = CGRect(x: 0, y: 0, width: 260, height: 180)
        pin.fit(in: smaller)
        #expect(pin.step == 12 && smaller.contains(pin.frame))
    }

    @Test func controlsAndStandaloneButtonLayout() {
        for (w, h, shown) in [(70, 70, true), (69, 70, false), (70, 69, false), (48, 48, false)] {
            let rect = CGRect(x: -1300, y: 180, width: w, height: h)
            let pin = PinPlacement(selection: rect, visible: desktop)
            #expect(pin.showsControls == shown)
            #expect(pin.detachedRow(in: desktop) == nil)
        }
        for y in [desktop.minY, desktop.maxY - 150] {
            let pin = PinPlacement(selection: CGRect(x: -1440, y: y, width: 200, height: 150), visible: desktop)
            let row = pin.detachedRow(in: desktop)
            #expect(row.map { desktop.contains($0) && $0.intersection(pin.frame).isEmpty } == true)
        }
        let button = PinPlacement.buttonFrame(for: selection, avoiding: .zero, in: desktop)
        #expect(button == CGRect(x: -692, y: 318, width: 32, height: 32))
        let fallback = PinPlacement.buttonFrame(for: desktop, avoiding: .zero, in: desktop)
        #expect(desktop.contains(fallback))
    }

    @Test func preciseInputsAccumulateUntilOneStepAndResetOnDirectionChange() {
        var wheel = PinZoomAccumulator()
        #expect(wheel.consume(0.75) == 0)
        #expect(wheel.consume(0.25) == 1)
        #expect(wheel.consume(-0.9) == 0)
        #expect(wheel.consume(1.2) == 1)
        wheel.reset()
        #expect(wheel.consume(-2.3) == -2)
    }
}

extension PinPlacementTests {
    @Test func filterExcludesOwnerOrAllVisiblePinsAndControlsOrFailsClosed() {
        #expect(PinCaptureFilter.choose(hasApplication: true, pinned: [4, 7], enumerated: [], owned: []) == .process)
        let overlapping = PinCaptureFilter.choose(hasApplication: false, pinned: [4, 7, 9],
                                                  enumerated: [2, 4, 5, 7, 9], owned: [5])
        #expect(overlapping == .windows([4, 5, 7, 9]))
        #expect(PinCaptureFilter.choose(hasApplication: false, pinned: [4, 7, 9], enumerated: [4, 7], owned: []) == .unavailable)
        #expect(PinCaptureFilter.choose(hasApplication: false, pinned: [], enumerated: [2], owned: []) == .windows([]))
    }
}
