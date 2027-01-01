import CoreGraphics
import Foundation

@main
enum WindowPanelOcclusionSmoke {
    static func main() {
        do {
            if let mode = CommandLine.arguments.dropFirst().first {
                try injectFailure(mode)
                throw SmokeError("injected failure was swallowed")
            }
            try checkWindowLayerSemantics()
            try checkPixelEvidence()
            try checkPanelReadbackFailures()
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

    private static let frame = CGRect(x: 1730, y: 974, width: 120, height: 96)
    private static let expected = PanelLayerReadbackPolicy(id: 9, owner: 42, layer: 3, level: 3, frame: frame,
                                                          point: CGPoint(x: 1775, y: 1022), below: 7)
    private static let valid = PanelLayerReadback(number: 9, record: .present(id: 9, owner: 42, layer: 3, onScreen: true),
        level: 3, frame: frame, top: 9, below: 7, visible: true, activeSpace: true, ownsWindow: true, ignoresMouse: false)
    private static let retired = PanelRecord.present(id: 9, owner: 42, layer: 3, onScreen: false)

    private static func checkPanelReadbackFailures() throws {
        func check(_ label: String, _ expectedState: PanelLayerReadbackPolicy.State,
                   _ change: (inout PanelLayerReadback) -> Void) throws {
            var policy = expected
            var sample = valid
            change(&sample)
            guard policy.observe(valid) == .waiting, policy.observe(sample) == expectedState else {
                throw SmokeError("bad panel read accepted: \(label)")
            }
            if expectedState == .waiting {
                guard policy.observe(valid) == .waiting, policy.observe(valid) == .ready else {
                    throw SmokeError("stale first read after \(label)")
                }
            }
            print("PANEL_CHECK fault=\(label) result=\(expectedState)")
        }
        try check("non-top", .waiting) { $0.top = 8 }
        try check("wrong-below", .waiting) { $0.below = 6 }
        try check("inactive-space", .waiting) { $0.activeSpace = false }
        try check("hidden", .waiting) { $0.visible = false }
        try check("missing", .waiting) { $0.record = PanelRecord([]) }
        try check("unreadable", .blocked("cg-unreadable")) { $0.record = PanelRecord(nil) }
        try check("invalid-number", .blocked("appkit-id")) { $0.number = -1 }
        try check("wrong-level", .blocked("appkit-level")) { $0.level = 0 }
        try check("pass-through", .blocked("click-through")) { $0.ignoresMouse = true }
        try check("wrong-owner", .blocked("cg-owner")) { $0.record = .present(id: 9, owner: 99, layer: 3, onScreen: true) }
        try check("unknown-owner", .blocked("cg-owner")) { $0.record = .present(id: 9, owner: nil, layer: 3, onScreen: true) }
        try check("wrong-number", .blocked("cg-id")) { $0.record = .present(id: 8, owner: 42, layer: 3, onScreen: true) }
        try check("wrong-layer", .blocked("cg-layer")) { $0.record = .present(id: 9, owner: 42, layer: 0, onScreen: true) }
        try check("offscreen", .waiting) { $0.record = retired }
        var outside = PanelLayerReadbackPolicy(id: 9, owner: 42, layer: 3, level: 3, frame: frame, point: .zero, below: 7)
        var desktop = PanelLayerReadbackPolicy(id: 9, owner: 42, layer: 3, level: 3, frame: frame,
                                              point: CGPoint(x: 1810, y: 1022), below: nil)
        var changed = valid
        changed.below = 0
        guard outside.observe(valid) == .blocked("frame-or-point"),
              desktop.observe(valid) == .waiting, desktop.observe(changed) == .waiting,
              desktop.observe(changed) == .ready else { throw SmokeError("point or consecutive reads") }

        for record in [retired, PanelRecord([])] {
            var policy = expected
            guard policy.cleanup(visible: false, record: record) == .waiting,
                  policy.cleanup(visible: true, record: record) == .waiting,
                  policy.cleanup(visible: false, record: record) == .waiting,
                  policy.cleanup(visible: false, record: valid.record) == .waiting,
                  policy.cleanup(visible: false, record: record) == .waiting,
                  policy.cleanup(visible: false, record: record) == .ready else { throw SmokeError("retirement streak") }
        }
        for record in [PanelRecord(nil), PanelRecord([[:]]), PanelRecord([[:], [:]]),
                       .present(id: 9, owner: 99, layer: 3, onScreen: false),
                       .present(id: 8, owner: 42, layer: 3, onScreen: false),
                       .present(id: 9, owner: 42, layer: 3, onScreen: nil)] {
            var policy = expected
            guard case .blocked = policy.cleanup(visible: false, record: record) else {
                throw SmokeError("invalid cleanup record \(record)")
            }
        }
        print("PANEL_CHECK point-miss=blocked consecutive=2 cleanup=absent-or-offscreen unreadable=blocked")
    }

    private static func injectFailure(_ mode: String) throws {
        var policy = expected
        var sample = valid
        sample.record = .present(id: 9, owner: 99, layer: 3, onScreen: true)
        try PanelLayerReadbackPolicy.withCleanup({
            _ = try policy.observe(sample).confirmed { SmokeError("injected-\($0)") }
        }, cleanup: {
            let records = [retired, mode == "--fail-cleanup" ? PanelRecord(nil) : PanelRecord([])]
            for record in records {
                let state = policy.cleanup(visible: false, record: record)
                if try state.confirmed(or: { SmokeError("cleanup-\($0)") }) {
                    print("PANEL_SMOKE_CLEANUP verified=true reads=2")
                    return
                }
            }
            throw SmokeError("incomplete cleanup")
        })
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
