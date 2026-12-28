import CoreGraphics
import Testing
@testable import FinepinCore

struct WindowCaptureTests {
    @Test func singleWindowPlanIncludesNativeShadowMargins() throws {
        let shadow = try FinepinWindowShadowInsets(top: 12, leading: 8, bottom: 4, trailing: 6)
        let window = try FinepinWindowCaptureWindow(id: 7,
                                                     contentFrame: CGRect(x: 100, y: 80, width: 300, height: 200),
                                                     shadowInsets: shadow)
        let plan = try FinepinWindowCapturePlan(windowsBackToFront: [window], selectedIDs: [7])

        #expect(plan.canvasBounds == CGRect(x: 92, y: 76, width: 314, height: 216))
        #expect(plan.placements == [FinepinWindowCapturePlacement(
            id: 7,
            contentFrame: window.contentFrame,
            renderedFrame: window.renderedFrame,
            canvasOrigin: .zero
        )])
    }

    @Test func multipleWindowsKeepBackToFrontOrderAndWhiteBackgroundContract() throws {
        let back = try FinepinWindowCaptureWindow(
            id: 1, contentFrame: CGRect(x: 0, y: 0, width: 100, height: 80),
            shadowInsets: try FinepinWindowShadowInsets(top: 2, leading: 2, bottom: 2, trailing: 2))
        let front = try FinepinWindowCaptureWindow(
            id: 2, contentFrame: CGRect(x: 60, y: 40, width: 120, height: 90),
            shadowInsets: try FinepinWindowShadowInsets(top: 4, leading: 3, bottom: 5, trailing: 6))
        let plan = try FinepinWindowCapturePlan(windowsBackToFront: [back, front], selectedIDs: [1, 2])

        #expect(plan.windowsBackToFront.map(\.id) == [1, 2])
        #expect(plan.placements.map(\.id) == [1, 2])
        #expect(plan.canvasBounds == CGRect(x: -2, y: -2, width: 188, height: 136))
        #expect(FinepinWindowCapturePlan.backgroundSRGBHex == "#FFFFFF")
        #expect(plan.placements[1].canvasOrigin == CGPoint(x: 59, y: 37))
    }

    @Test func closedWindowRejectsTheWholeSelection() throws {
        let window = try FinepinWindowCaptureWindow(id: 11, contentFrame: CGRect(x: 0, y: 0, width: 40, height: 40))
        #expect(throws: FinepinWindowCapturePlan.Error.closedWindow(11)) {
            try FinepinWindowCapturePlan(windowsBackToFront: [window], selectedIDs: [11], availableWindowIDs: [])
        }
    }

    @Test func partialMetadataRejectsWithoutProducingAPlan() throws {
        let window = try FinepinWindowCaptureWindow(id: 11, contentFrame: CGRect(x: 0, y: 0, width: 40, height: 40))
        #expect(throws: FinepinWindowCapturePlan.Error.missingWindowMetadata(12)) {
            try FinepinWindowCapturePlan(windowsBackToFront: [window], selectedIDs: [11, 12])
        }
    }

    @Test func invalidInputsAreRejectedBeforeComposition() throws {
        #expect(throws: FinepinWindowCapturePlan.Error.emptySelection) {
            try FinepinWindowCapturePlan(windowsBackToFront: [], selectedIDs: [])
        }
        #expect(throws: FinepinWindowCapturePlan.Error.invalidWindowBounds(0)) {
            try FinepinWindowCaptureWindow(id: 0, contentFrame: CGRect(x: 0, y: 0, width: 20, height: 20))
        }
        #expect(throws: FinepinWindowCapturePlan.Error.invalidWindowBounds(8)) {
            try FinepinWindowCaptureWindow(id: 8, contentFrame: CGRect(x: 0, y: 0, width: 0, height: 20))
        }
        #expect(throws: FinepinWindowCapturePlan.Error.invalidShadowInsets) {
            try FinepinWindowShadowInsets(top: -1)
        }
    }

    @Test func duplicateWindowMetadataIsRejected() throws {
        let a = try FinepinWindowCaptureWindow(id: 4, contentFrame: CGRect(x: 0, y: 0, width: 40, height: 40))
        let b = try FinepinWindowCaptureWindow(id: 4, contentFrame: CGRect(x: 50, y: 50, width: 40, height: 40))
        #expect(throws: FinepinWindowCapturePlan.Error.duplicateWindowID(4)) {
            try FinepinWindowCapturePlan(windowsBackToFront: [a, b], selectedIDs: [4])
        }
    }
}
