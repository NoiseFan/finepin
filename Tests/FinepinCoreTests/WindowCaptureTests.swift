import CoreGraphics
import Testing
@testable import FinepinCore

struct WindowCaptureTests {
    @Test func nativeRenderedFrameProvidesAuditableShadowInsets() throws {
        let window = try FinepinWindowCaptureWindow(
            id: 7,
            contentFrame: CGRect(x: 100, y: 80, width: 300, height: 200),
            renderedFrame: CGRect(x: 92, y: 76, width: 314, height: 216),
            screenIdentifier: "display-1",
            backingScale: 2)
        let expectedInsets = try FinepinWindowShadowInsets(top: 12,
                                                           leading: 8,
                                                           bottom: 4,
                                                           trailing: 6)

        #expect(window.shadowSource == .nativeCapture)
        #expect(window.shadowInsets == expectedInsets)
        #expect(window.renderedFrame == CGRect(x: 92, y: 76, width: 314, height: 216))
    }

    @Test func multipleWindowsKeepBackToFrontOrderAndOpaqueWhiteBackground() throws {
        let back = try FinepinWindowCaptureWindow(
            id: 1,
            contentFrame: CGRect(x: 0, y: 0, width: 100, height: 80),
            renderedFrame: CGRect(x: -2, y: -2, width: 104, height: 84),
            screenIdentifier: "display-1",
            backingScale: 2)
        let front = try FinepinWindowCaptureWindow(
            id: 2,
            contentFrame: CGRect(x: 60, y: 40, width: 120, height: 90),
            renderedFrame: CGRect(x: 57, y: 35, width: 129, height: 99),
            screenIdentifier: "display-1",
            backingScale: 2)
        let plan = try FinepinWindowCapturePlan(windowsBackToFront: [back, front],
                                                selectedIDs: [1, 2])

        #expect(plan.windowsBackToFront.map(\.id) == [1, 2])
        #expect(plan.placements.map(\.id) == [1, 2])
        #expect(plan.canvasBounds == CGRect(x: -2, y: -2, width: 188, height: 136))
        #expect(plan.outputScale == 2)
        #expect(plan.canvasPixelSize.width == 376)
        #expect(plan.canvasPixelSize.height == 272)
        #expect(plan.placements[1].canvasOrigin == CGPoint(x: 59, y: 37))
        #expect(plan.placements[1].pixelFrame == CGRect(x: 118, y: 74, width: 258, height: 198))
        #expect(FinepinWindowCapturePlan.backgroundSRGBHex == "#FFFFFF")
        #expect(FinepinWindowCapturePlan.backgroundSRGBComponents.red == 1)
        #expect(FinepinWindowCapturePlan.backgroundSRGBComponents.green == 1)
        #expect(FinepinWindowCapturePlan.backgroundSRGBComponents.blue == 1)
        #expect(FinepinWindowCapturePlan.backgroundSRGBComponents.alpha == 1)
    }

    @Test func mixedDisplayScalesUseOutputScaleAndRetainSourceScale() throws {
        let primary = try FinepinWindowCaptureWindow(
            id: 10,
            contentFrame: CGRect(x: 0, y: 0, width: 100, height: 50),
            renderedFrame: CGRect(x: 0, y: 0, width: 100, height: 50),
            screenIdentifier: "display-primary",
            backingScale: 1)
        let retina = try FinepinWindowCaptureWindow(
            id: 11,
            contentFrame: CGRect(x: 120, y: 30, width: 80, height: 40),
            renderedFrame: CGRect(x: 118, y: 28, width: 84, height: 44),
            screenIdentifier: "display-retina",
            backingScale: 2)
        let plan = try FinepinWindowCapturePlan(windowsBackToFront: [primary, retina],
                                                selectedIDs: [10, 11])

        #expect(plan.outputScale == 2)
        #expect(plan.canvasBounds == CGRect(x: 0, y: 0, width: 202, height: 72))
        #expect(plan.canvasPixelSize.width == 404)
        #expect(plan.canvasPixelSize.height == 144)
        #expect(plan.placements[0].sourceScale == 1)
        let primaryPixelSize = try FinepinPixelSize(width: 100, height: 50)
        #expect(plan.placements[0].sourcePixelSize == primaryPixelSize)
        #expect(plan.placements[1].sourceScale == 2)
        let retinaPixelSize = try FinepinPixelSize(width: 168, height: 88)
        #expect(plan.placements[1].sourcePixelSize == retinaPixelSize)
        #expect(plan.placements[1].pixelFrame == CGRect(x: 236, y: 56, width: 168, height: 88))
    }

    @Test func closedWindowRejectsTheWholeSelection() throws {
        let window = try FinepinWindowCaptureWindow(
            id: 11,
            contentFrame: CGRect(x: 0, y: 0, width: 40, height: 40),
            renderedFrame: CGRect(x: 0, y: 0, width: 40, height: 40),
            screenIdentifier: "display-1",
            backingScale: 1)
        #expect(throws: FinepinWindowCapturePlan.Error.closedWindow(11)) {
            try FinepinWindowCapturePlan(windowsBackToFront: [window],
                                         selectedIDs: [11],
                                         availableWindowIDs: [])
        }
    }

    @Test func partialMetadataRejectsWithoutProducingAPlan() throws {
        let window = try FinepinWindowCaptureWindow(
            id: 11,
            contentFrame: CGRect(x: 0, y: 0, width: 40, height: 40),
            renderedFrame: CGRect(x: 0, y: 0, width: 40, height: 40),
            screenIdentifier: "display-1",
            backingScale: 1)
        #expect(throws: FinepinWindowCapturePlan.Error.missingWindowMetadata(12)) {
            try FinepinWindowCapturePlan(windowsBackToFront: [window],
                                         selectedIDs: [11, 12])
        }
    }

    @Test func invalidInputsAreRejectedBeforeComposition() throws {
        #expect(throws: FinepinWindowCapturePlan.Error.emptySelection) {
            try FinepinWindowCapturePlan(windowsBackToFront: [], selectedIDs: [])
        }
        #expect(throws: FinepinWindowCapturePlan.Error.invalidWindowBounds(0)) {
            try FinepinWindowCaptureWindow(
                id: 0,
                contentFrame: CGRect(x: 0, y: 0, width: 20, height: 20),
                renderedFrame: CGRect(x: 0, y: 0, width: 20, height: 20),
                screenIdentifier: "display-1",
                backingScale: 1)
        }
        #expect(throws: FinepinWindowCapturePlan.Error.invalidWindowBounds(8)) {
            try FinepinWindowCaptureWindow(
                id: 8,
                contentFrame: CGRect(x: 0, y: 0, width: 0, height: 20),
                renderedFrame: CGRect(x: 0, y: 0, width: 20, height: 20),
                screenIdentifier: "display-1",
                backingScale: 1)
        }
        #expect(throws: FinepinWindowCapturePlan.Error.invalidScreenMetadata(8)) {
            try FinepinWindowCaptureWindow(
                id: 8,
                contentFrame: CGRect(x: 0, y: 0, width: 20, height: 20),
                renderedFrame: CGRect(x: 0, y: 0, width: 20, height: 20),
                screenIdentifier: "",
                backingScale: 1)
        }
        #expect(throws: FinepinWindowCapturePlan.Error.invalidShadowInsets) {
            try FinepinWindowShadowInsets(top: -1)
        }
    }

    @Test func invalidRenderedBoundsAreRejected() throws {
        #expect(throws: FinepinWindowCapturePlan.Error.invalidRenderedBounds) {
            try FinepinWindowCaptureWindow(
                id: 8,
                contentFrame: CGRect(x: 10, y: 10, width: 20, height: 20),
                renderedFrame: CGRect(x: 11, y: 10, width: 20, height: 20),
                screenIdentifier: "display-1",
                backingScale: 1)
        }
    }

    @Test func duplicateWindowMetadataIsRejected() throws {
        let a = try FinepinWindowCaptureWindow(
            id: 4,
            contentFrame: CGRect(x: 0, y: 0, width: 40, height: 40),
            renderedFrame: CGRect(x: 0, y: 0, width: 40, height: 40),
            screenIdentifier: "display-1",
            backingScale: 1)
        let b = try FinepinWindowCaptureWindow(
            id: 4,
            contentFrame: CGRect(x: 50, y: 50, width: 40, height: 40),
            renderedFrame: CGRect(x: 50, y: 50, width: 40, height: 40),
            screenIdentifier: "display-1",
            backingScale: 1)
        #expect(throws: FinepinWindowCapturePlan.Error.duplicateWindowID(4)) {
            try FinepinWindowCapturePlan(windowsBackToFront: [a, b], selectedIDs: [4])
        }
    }
}
