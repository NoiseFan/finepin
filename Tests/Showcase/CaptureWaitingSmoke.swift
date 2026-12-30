import AppKit

@MainActor
final class WaitingBoard {
    var value: String?
    var writes = 0
    var clears = 0
    func clearContents() { clears += 1; value = nil }
    func setString(_ text: String, forType type: NSPasteboard.PasteboardType) -> Bool {
        precondition(type == .string)
        value = text
        writes += 1
        return true
    }
}

@main
@MainActor
struct CaptureWaitingSmoke {
    static var forbiddenBoard: NSPasteboard { preconditionFailure("Unexpected pasteboard access") }
    static let frame = CGRect(x: 0, y: 0, width: 640, height: 400)
    static let scale = Int(CommandLine.arguments[2])!

    static func render(_ view: SelectionOverlayView) -> CGContext {
        precondition(view.window == nil)
        let c = CGContext(data: nil, width: 640 * scale, height: 400 * scale, bitsPerComponent: 8,
                          bytesPerRow: 640 * scale * 4, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        c.scaleBy(x: CGFloat(scale), y: CGFloat(scale))
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: c, flipped: false)
        view.draw(view.bounds)
        return c
    }

    static func rgb(_ c: CGContext, _ x: CGFloat, _ y: CGFloat) -> Int {
        let col = Int(x * CGFloat(scale)), row = c.height - Int(y * CGFloat(scale)) - 1
        let p = c.data!.assumingMemoryBound(to: UInt8.self) + row * c.bytesPerRow + col * 4
        return Int(p[0]) << 16 | Int(p[1]) << 8 | Int(p[2])
    }

    static func write(_ c: CGContext, _ name: String) throws {
        let dir = URL(fileURLWithPath: CommandLine.arguments[1])
        let data = ScreenshotFile.rasterOnlyPNG(c.makeImage()!.screenshotPNG()!)!
        try data.write(to: dir.appendingPathComponent(name + ".png"), options: .atomic)
    }

    static func key(_ code: UInt16, _ flags: NSEvent.ModifierFlags = []) -> NSEvent {
        NSEvent.keyEvent(with: code == 56 ? .flagsChanged : .keyDown, location: .zero, modifierFlags: flags,
                         timestamp: 0, windowNumber: 0, context: nil,
                         characters: code == 24 ? (flags.contains(.shift) ? "+" : "=") : "",
                         charactersIgnoringModifiers: code == 24 ? "=" : "", isARepeat: false, keyCode: code)!
    }

    static func check(_ condition: Bool, _ message: String) {
        if !condition {
            FileHandle.standardError.write(Data("FAIL \(message)\n".utf8))
            exit(1)
        }
    }

    static func main() throws {
        let chinese = CommandLine.arguments.last == "(zh-Hans)"
        let text = String(localized: "capture.shortcut.hint")
        let lines = text.components(separatedBy: "\n")
        precondition(lines.count == 4 && zip(lines, ["Shift", "F", "C", "R"]).allSatisfy { $0.contains($1) })
        precondition(lines[0].hasPrefix(chinese ? "按住" : "Hold"))
        let hint = SelectionOverlayView.shortcutHintLayout(bounds: frame)!
        precondition(hint.backgroundRect.size == CGSize(width: chinese ? 200 : 312, height: 96))
        let moved = SelectionOverlayView.shortcutHintLayout(bounds: frame, avoiding: hint.backgroundRect)!
        precondition(!moved.backgroundRect.intersects(hint.backgroundRect))
        precondition(SelectionOverlayView.shortcutHintLayout(bounds: CGRect(x: 0, y: 0, width: 25, height: 29)) == nil)
        let board = WaitingBoard()
        var picker = FinepinWindowSelectionController(targets: FinepinWindowTargets(frontToBack: [
            .init(id: 11, bounds: CGRect(x: 40, y: 40, width: 120, height: 100)),
            .init(id: 22, bounds: CGRect(x: 250, y: 40, width: 120, height: 100))
        ]))
        var confirmed = [Set<UInt32>]()
        var zoomIns = 0
        var pointer = CGPoint(x: 484, y: 145)
        var overlays = [SelectionOverlayView]()
        var actions = [String]()
        func refresh() -> SelectionOverlayView? {
            SelectionOverlayView.refreshMagnifier(in: overlays.enumerated().map { index, view in
                (view, CGPoint(x: pointer.x - CGFloat(index) * frame.width, y: pointer.y))
            })
        }
        func updateWaiting() {
            for target in overlays {
                target.updateWaitingState(hasSelection: !picker.selectedWindowIDs.isEmpty,
                                          selectingMultiple: picker.isSelectingMultiple)
            }
        }
        func make(_ image: CGImage, id: UInt32) -> SelectionOverlayView {
            let view = SelectionOverlayView(image: image, displayID: id, onPointerDown: { _, _ in preconditionFailure() },
                onPointerMove: { _ in preconditionFailure() }, onPointerUp: { _, _ in preconditionFailure() },
                onShiftChanged: { held in
                    switch picker.setShiftHeld(held) {
                    case .ignored:
                        updateWaiting()
                        if !held { _ = refresh() }
                    case .confirmed(let ids):
                        confirmed.append(ids)
                        for target in overlays { target.setMagnifierVisible(false) }
                    default: check(false, "Unexpected Shift result")
                    }
                }, onZoomIn: {
                    zoomIns += 1
                    refresh()?.changeMagnifierZoom(increasing: true)
                },
                onZoomOut: { refresh()?.changeMagnifierZoom(increasing: false) },
                onCopyColor: { precondition(refresh()?.copyMagnifierColor(to: board) == true) },
                onOutput: { actions.append($0.rawValue) }, onFullScreen: { _ in actions.append("F") },
                onRestore: { _ in
                    let display = DisplaySnapshot(identifier: "fixture", pixelWidth: image.width,
                                                  pixelHeight: image.height, scale: 2)
                    precondition(LastSelectionStore().restoreCandidate(for: display) == nil)
                    actions.append("R")
                }, onCancel: { preconditionFailure() })
            view.frame = frame
            return view
        }

        let lake = make(LakeScene(night: false, scale: 1).draw(), id: 1)
        let grid = CGContext(data: nil, width: 640, height: 400, bitsPerComponent: 8, bytesPerRow: 2560,
                             space: CGColorSpace(name: CGColorSpace.sRGB)!,
                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        for y in 0..<400 {
            for x in 0..<640 {
                let p = grid.data!.assumingMemoryBound(to: UInt8.self) + y * grid.bytesPerRow + x * 4
                p[0] = UInt8(truncatingIfNeeded: x)
                p[1] = UInt8(truncatingIfNeeded: y)
                p[2] = 0x41
                p[3] = 255
            }
        }
        let second = make(grid.makeImage()!, id: 2)
        overlays = [lake, second]
        defer { overlays.removeAll() }
        precondition(refresh() === lake)
        let initial = render(lake)
        let data = lake.image.dataProvider!.data!
        let source = CFDataGetBytePtr(data)! + 510 * lake.image.bytesPerRow + 968 * 4
        let direct = Int(source[0]) << 16 | Int(source[1]) << 8 | Int(source[2])
        let center = MagnifierPlacement(pointer: pointer, canvas: frame)!.lens
        precondition(rgb(initial, center.midX, center.midY) == direct)
        precondition(lake.magnifierColorHex == String(format: "#%06X", direct))
        print("PASS source (968,510) matches rendered center and label input", lake.magnifierColorHex!)
        try write(initial, "waiting")
        for row in 0..<4 {
            let y = Int(hint.textRect.minY) + row * 19
            let ink = (y..<(y + 19)).contains { line in
                (24..<Int(hint.textRect.maxX)).contains { rgb(initial, CGFloat($0), CGFloat(line)) > 0x999999 }
            }
            precondition(ink, "Missing hint row")
        }
        lake.flagsChanged(with: key(56, .shift))
        precondition(!lake.isWaitingForCapture && lake.magnifierColorHex == nil)
        let hidden = render(lake)
        precondition(rgb(hidden, 15, 30) != 0)
        lake.keyDown(with: key(8))
        precondition(board.writes == 0)
        pointer = CGPoint(x: frame.width + 33, y: frame.height - 40)
        lake.flagsChanged(with: key(56))
        precondition(lake.magnifierColorHex == nil && second.magnifierColorHex == "#212841")
        lake.keyDown(with: key(8))
        precondition(board.writes == 1 && board.value == "#212841")
        lake.keyDown(with: key(3))
        lake.keyDown(with: key(15))
        precondition(actions == ["F", "R"])
        precondition(lake.selection == nil && board.value == "#212841" && board.writes == 1 && board.clears == 1)

        func checkSample(_ local: CGPoint) {
            pointer = CGPoint(x: frame.width + local.x, y: local.y)
            precondition(refresh() === second)
            let lens = MagnifierPlacement(pointer: local, canvas: frame)!.lens
            let c = render(second)
            let color = (Int(local.x) & 255) << 16 | (Int(frame.height - local.y) & 255) << 8 | 0x41
            precondition(rgb(c, lens.midX, lens.midY) == color, "Wrong center at \(local)")
            precondition(second.magnifierColorHex == String(format: "#%06X", color))
            precondition(rgb(c, lens.minX, lens.midY) == 0x0077F6)
            precondition(rgb(c, lens.maxX - 1, lens.midY) == 0x0077F6)
        }
        for point in [CGPoint(x: 0, y: 400), CGPoint(x: 639, y: 400), CGPoint(x: 0, y: 1),
                      CGPoint(x: 639, y: 1), CGPoint(x: 527, y: 399), CGPoint(x: 1, y: 98)] {
            checkSample(point)
        }
        checkSample(CGPoint(x: 321, y: 201))
        let normal = render(second)
        let lens = MagnifierPlacement(pointer: CGPoint(x: 321, y: 201), canvas: frame)!.lens
        for distance in [-53.0, -14, 14, 53] {
            for horizontal in [true, false] {
                let x = lens.midX + (horizontal ? distance : 0)
                let y = lens.midY + (horizontal ? 0 : distance)
                let original = rgb(normal, horizontal ? x : x - 3, horizontal ? y - 3 : y)
                let guide = rgb(normal, x, y)
                for shift in [0, 8, 16] {
                    let base = Double((original >> shift) & 255)
                    let blue = Double((0x0077F6 >> shift) & 255)
                    let actual = Double((guide >> shift) & 255)
                    precondition(abs(actual - (0.88 * base + 0.12 * blue)) <= 2)
                }
            }
        }
        precondition(rgb(normal, lens.midX - 2, lens.midY) != rgb(normal, lens.midX, lens.midY))
        precondition(rgb(normal, lens.minX + 50, lens.minY + 6) == 0x0077F6)
        precondition(rgb(normal, lens.minX + 20, lens.minY + 14) == 0x0077F6)
        second.keyDown(with: key(27))
        checkSample(CGPoint(x: 321, y: 201))
        let zoomed = render(second)
        precondition(memcmp(normal.data!, zoomed.data!, normal.height * normal.bytesPerRow) != 0)
        second.flagsChanged(with: key(56, .shift))
        second.keyDown(with: key(24, .shift))
        check(!second.magnifierVisible && second.magnifierColorHex == nil, "Shift must keep the lens hidden")
        second.flagsChanged(with: key(56))
        let back = render(second)
        check(zoomIns == 1 && memcmp(normal.data!, back.data!, normal.height * normal.bytesPerRow) == 0,
              "Minus then Shift and plus must restore the initial image")

        // Deliver the keys to A but move the pointer to B while Shift is held.
        second.keyDown(with: key(24))
        let expected = render(second)
        second.keyDown(with: key(27))
        let target = pointer
        pointer = CGPoint(x: 484, y: 145)
        _ = refresh()
        lake.flagsChanged(with: key(56, .shift))
        pointer = target
        lake.keyDown(with: key(24, .shift))
        lake.flagsChanged(with: key(56))
        let actual = render(second)
        check(zoomIns == 3 && confirmed.isEmpty && lake.magnifierColorHex == nil && second.magnifierColorHex == "#41C741",
              "Empty Shift and plus must preserve color without confirming windows")
        check(memcmp(actual.data!, expected.data!, actual.height * actual.bytesPerRow) == 0,
              "Shift and plus must match one equals step on the pointer display")

        lake.flagsChanged(with: key(56, .shift))
        for x: CGFloat in [65, 265] {
            let p = CGPoint(x: x, y: 60)
            picker.beginPointer(at: p, display: frame, displayID: 1, shiftHeld: true)
            _ = picker.endPointer(at: p, display: frame, displayID: 1, shiftHeld: true)
            updateWaiting()
        }
        lake.keyDown(with: key(24, .shift))
        check(zoomIns == 3 && picker.selectedWindowIDs == [11, 22] && confirmed.isEmpty, "Group changed before release")
        lake.flagsChanged(with: key(56))
        check(confirmed == [[11, 22]] && !second.magnifierVisible, "Release must confirm the group exactly once")
        print("PASS Shift-down, plus, Shift-up zoom, cross-display routing, unchanged color and single group confirmation")
        second.updateWaitingState(hasSelection: false, selectingMultiple: false)
        second.previewImage = second.image
        precondition(!second.isWaitingForCapture && second.magnifierColorHex == nil)
        second.previewImage = nil
        second.selection = CGRect(x: 100, y: 50, width: 250, height: 180)
        second.selectedPixels = CGRect(x: 100, y: 170, width: 250, height: 180)
        second.showsRegionToolbar = true
        second.keyDown(with: key(8))
        second.keyDown(with: key(8, .command))
        precondition(!second.isWaitingForCapture && board.writes == 1 && actions == ["F", "R", "copy"])
        precondition(second.setSelectionSizeDisabled(true) && !second.isWaitingForCapture)
        print("PASS \(CommandLine.arguments.last!) \(scale)x four hints, Shift release across displays, color vs copy, F/R, clipped samples and zoom")
    }
}
