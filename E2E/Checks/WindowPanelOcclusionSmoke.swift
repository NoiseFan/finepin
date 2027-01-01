import CoreGraphics
import Foundation

@main
enum WindowPanelOcclusionSmoke {
    static func main() {
        do {
            try checkWindowLayerSemantics()
            try checkPixelEvidence()
            print("PANEL_OCCLUSION_SMOKE PASS blocked-window=1 blocked-desktop=1 recovered-window=1 pixel-positive-negative=1")
        } catch {
            print("PANEL_OCCLUSION_SMOKE FAIL \(error)")
            exit(1)
        }
    }

    private static func checkWindowLayerSemantics() throws {
        let display = CGRect(x: 0, y: 0, width: 240, height: 180)
        let window = CGRect(x: 70, y: 40, width: 100, height: 90)
        let selectable = FinepinWindowTargets.Entry(id: 2, bounds: window)
        let cases = [("window", CGRect(x: 60, y: 30, width: 50, height: 50), CGPoint(x: 80, y: 50)),
                     ("desktop", CGRect(x: 0, y: 0, width: 40, height: 40), CGPoint(x: 20, y: 20))]
        for (name, panelBounds, point) in cases {
            let panel = FinepinWindowTargets.Entry(id: 900, bounds: panelBounds, blockingSurface: true)
            var picker = FinepinWindowSelectionController(targets: .init(frontToBack: [panel, selectable]))
            picker.updatePointer(at: point, display: display, displayID: 1)
            guard picker.highlights(on: display, displayID: 1).hovered == nil else {
                throw SmokeError("\(name) highlighted through nonzero layer")
            }
            picker.beginPointer(at: point, display: display, displayID: 1, shiftHeld: false)
            guard picker.endPointer(at: point, display: display, displayID: 1, shiftHeld: false) == .ignored,
                  picker.selectedWindowIDs.isEmpty else {
                throw SmokeError("\(name) click penetrated blocking layer")
            }
        }
        var recovered = FinepinWindowSelectionController(targets: .init(frontToBack: [selectable]))
        let exposed = CGPoint(x: 150, y: 70)
        recovered.updatePointer(at: exposed, display: display, displayID: 1)
        guard recovered.highlights(on: display, displayID: 1).hovered == window else {
            throw SmokeError("level-zero window did not recover hover")
        }
        recovered.beginPointer(at: exposed, display: display, displayID: 1, shiftHeld: false)
        guard recovered.endPointer(at: exposed, display: display, displayID: 1, shiftHeld: false)
                == .confirmed([2], displayID: 1) else {
            throw SmokeError("level-zero window did not confirm")
        }
    }

    private static func checkPixelEvidence() throws {
        let noOutline = image(width: 16, height: 40, pixels: { _, _ in (46, 56, 71, 255) })
        let outline = image(width: 16, height: 40, pixels: { x, y in
            let yellow = (x == 7 || x == 8) && (y % 10 < 6)
            return yellow ? (238, 191, 27, 255) : (46, 56, 71, 255)
        })
        let sparse = image(width: 16, height: 40, pixels: { x, y in
            x == 0 && y == 0 ? (238, 191, 27, 255) : (0, 0, 0, 0)
        })
        let block = image(width: 16, height: 40, pixels: { x, y in
            (x == 7 || x == 8) && y < 4 ? (238, 191, 27, 255) : (46, 56, 71, 255)
        })
        guard let clean = PanelOcclusionPixelEvidence.inspect(noOutline),
              PanelOcclusionPixelEvidence.acceptsNoOutline(clean) else {
            throw SmokeError("no-outline pixel evidence rejected")
        }
        guard let active = PanelOcclusionPixelEvidence.inspect(outline),
              PanelOcclusionPixelEvidence.acceptsYellowOutline(active) else {
            throw SmokeError("yellow-outline pixel evidence missing")
        }
        guard let sparseReport = PanelOcclusionPixelEvidence.inspect(sparse),
              !PanelOcclusionPixelEvidence.acceptsNoOutline(sparseReport),
              let blockReport = PanelOcclusionPixelEvidence.inspect(block),
              !PanelOcclusionPixelEvidence.acceptsYellowOutline(blockReport) else {
            throw SmokeError("invalid sparse or block evidence accepted")
        }
    }

    private static func image(width: Int, height: Int,
                              pixels: (Int, Int) -> (UInt8, UInt8, UInt8, UInt8)) -> CGImage {
        let bytes = (0..<(width * height)).flatMap { index -> [UInt8] in
            let x = index % width
            let y = index / width
            let value = pixels(x, y)
            return [value.0, value.1, value.2, value.3]
        }
        let provider = CGDataProvider(data: Data(bytes) as CFData)!
        let space = CGColorSpace(name: CGColorSpace.sRGB)!
        return CGImage(width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32,
                       bytesPerRow: width * 4, space: space,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: false,
                       intent: .defaultIntent)!
    }

    private struct SmokeError: Error, CustomStringConvertible {
        let message: String
        init(_ message: String) { self.message = message }
        var description: String { message }
    }
}
