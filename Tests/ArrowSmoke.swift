import AppKit

extension RegionToolbarSmoke {
    static let arrowStyle = ShapeStyle(rgb: 0x008EF7, width: 6)

    static func exerciseArrow(_ controller: RegionCaptureController, board: NSPasteboard, folder: URL,
                              interactive: Bool) throws {
        if interactive { try interactiveArrow(controller) }
        for destination in ["copy", "file", "editor"] {
            let view = try selectedOverlay(controller)
            let canvas = try chooseRectangle(view)
            try draw(canvas, from: CGPoint(x: 100, y: 34), to: CGPoint(x: 152, y: 118))
            let buttons = view.subviews.compactMap { $0 as? ShotToolbar }.first!.subviews.compactMap { $0 as? NSButton }
            guard let arrow = buttons.first(where: { $0.accessibilityIdentifier() == "tool.arrow" }) else {
                throw Failure("missing arrow tool")
            }
            arrow.performClick(nil)
            view.layoutSubtreeIfNeeded()
            precondition(canvas.selectedTool == .arrow && canvas.document!.markup.style == ShapeStyle())
            let stylePanel = view.subviews.compactMap { $0 as? ShapeStyleControls }.first!
            guard let blue = stylePanel.subviews.first(where: { $0.accessibilityIdentifier() == "arrow.blue" }) as? NSButton,
                  let dial = stylePanel.subviews.first(where: { $0.accessibilityIdentifier() == "arrow.width" }) else {
                throw Failure("arrow style controls missing")
            }
            blue.performClick(nil)
            precondition(dial.accessibilityPerformIncrement() && dial.accessibilityPerformIncrement())
            buttons[0].performClick(nil)
            precondition(canvas.document!.markup.style == ShapeStyle())
            arrow.performClick(nil)
            precondition(canvas.document!.markup.style == arrowStyle)
            try draw(canvas, from: CGPoint(x: 186, y: 72), to: CGPoint(x: 220, y: 72))
            try draw(canvas, from: CGPoint(x: 202, y: 72), to: CGPoint(x: 210, y: 84))
            try draw(canvas, from: CGPoint(x: 228, y: 84), to: CGPoint(x: 40, y: 84))
            let before = canvas.document!.markup.marks
            try verifyArrow(before, start: CGPoint(x: 194, y: 84), end: CGPoint(x: 40, y: 84))
            let actions = try controls(view)
            let data: Data?
            switch destination {
            case "copy":
                try capturePreview(view, key: "FINEPIN_ARROW_PREVIEW")
                data = try freshCopy(on: board, from: view.window) {
                    actions[4].performClick(nil)
                }
            case "file":
                let previous = Set(try files(in: folder))
                actions[2].performClick(nil)
                let created = Set(try files(in: folder)).subtracting(previous)
                guard created.count == 1, let file = created.first else { throw Failure("missing arrow file") }
                data = try Data(contentsOf: file)
            default:
                buttons.first { $0.accessibilityIdentifier() == "undo" }!.performClick(nil)
                try verifyArrow(canvas.document!.markup.marks, start: CGPoint(x: 194, y: 84), end: CGPoint(x: 228, y: 84))
                // Dropping the start on the end must not clear this redo branch.
                try draw(canvas, from: CGPoint(x: 194, y: 84), to: CGPoint(x: 228, y: 84))
                precondition(canvas.document!.canRedo)
                actions[1].performClick(nil)
                let editor = try focusedCanvas()
                precondition(editor.selectedTool == .arrow && editor.document?.markup.style == arrowStyle)
                let controls = try editorButtons(editor)
                controls[1].performClick(nil)
                guard editor.document?.markup.marks == before, editor.document?.markup.selected == 1,
                      editor.document?.canRedo == false else {
                    throw Failure("missing arrow redo: expected the original ordered rectangle and flipped arrow")
                }
                try capturePreview(editor.superview!, key: "FINEPIN_ARROW_EDITOR_PREVIEW")
                editor.select(.rectangle)
                precondition(editor.document?.markup.style == ShapeStyle())
                // Move by one of the arrow wings while Rectangle remains active.
                let wing = CGPoint(x: 58, y: 95)
                try draw(editor, from: wing, to: CGPoint(x: 68, y: 105))
                guard let marks = editor.document?.markup.marks, marks.count == 2,
                      case .arrow(let moved) = marks.last?.geometry,
                      abs(moved.start.x - 204) < 0.01, abs(moved.end.y - 94) < 0.01 else {
                    throw Failure("wing drag did not move the complete arrow")
                }
                controls[0].performClick(nil)
                editor.deleteSelection()
                precondition(editor.document?.markup.marks == [before[0]])
                controls[0].performClick(nil)
                precondition(editor.document?.markup.marks == before)
                data = try freshCopy(on: board, from: editor.window) {
                    controls[5].performClick(nil)
                }
            }
            try verifyMixedPixels(data)
            print("PASS mixed arrow/rectangle \(destination) direction, wing, old positions, overlap, no controls")
        }
    }

    static func verifyArrow(_ marks: [ShapeMark], start: CGPoint, end: CGPoint) throws {
        guard marks.count == 2, marks[0].rect == CGRect(x: 100, y: 34, width: 52, height: 84),
              marks[0].style == ShapeStyle(), marks[1].style == arrowStyle,
              case .arrow(let arrow) = marks[1].geometry, arrow.start == start, arrow.end == end else {
            throw Failure("expected a red rectangle below a blue arrow with exact ordered endpoints")
        }
    }

    static func verifyMixedPixels(_ data: Data?) throws {
        guard let data, let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              image.width == 256, image.height == 144 else { throw Failure("unexpected mixed PNG") }
        let bitmap = CGContext(data: nil, width: 256, height: 144, bitsPerComponent: 8, bytesPerRow: 1024,
                               space: CGColorSpace(name: CGColorSpace.sRGB)!,
                               bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        bitmap.draw(image, in: CGRect(x: 0, y: 0, width: 256, height: 144))
        let bytes = bitmap.data!.assumingMemoryBound(to: UInt8.self)
        // Independent fixture mask. A horizontal arrow points left. Its
        // 24-pixel wings extend right by 20.264 and vertically by 12.86.
        var verified = 0
        for y in 0..<144 {
            for x in 0..<256 {
                let dx = Double(x) + 0.5 - 40
                let dy = abs(Double(y) + 0.5 - 84)
                let t = min(1, max(0, (20.264 * dx + 12.86 * dy) / (24 * 24)))
                let wing = hypot(dx - t * 20.264, dy - t * 12.86)
                let shaft = hypot(max(0, max(-dx, dx - 154)), dy)
                let distance = min(shaft, wing)
                let i = (y * 256 + x) * 4
                guard bytes[i + 3] == 255 else { throw Failure("mixed alpha") }
                if abs(distance - 3) < 0.8 { continue } // antialiased stroke boundary
                let box = (98..<154).contains(x) && (32..<120).contains(y)
                    && !((102..<150).contains(x) && (36..<116).contains(y))
                var color = colors[(x >= 128 ? 1 : 0) + (y >= 72 ? 2 : 0)]
                if box { color = NSColor(srgbRed: 1, green: 59 / 255, blue: 48 / 255, alpha: 1) }
                if distance < 3 { color = NSColor(srgbRed: 0, green: 122 / 255, blue: 1, alpha: 1) }
                guard abs(CGFloat(bytes[i]) - color.redComponent * 255) <= 1,
                      abs(CGFloat(bytes[i + 1]) - color.greenComponent * 255) <= 1,
                      abs(CGFloat(bytes[i + 2]) - color.blueComponent * 255) <= 1 else {
                    throw Failure("mixed pixel mismatch at (\(x), \(y))")
                }
                verified += 1
            }
        }
        precondition(verified > 35_000)
        print("PASS mixed PNG color samples=\(verified), opaque pixels=36864")
    }

    static func interactiveArrow(_ controller: RegionCaptureController) throws {
        let quick = try selectedOverlay(controller)
        fputs("Draw a rectangle, choose Arrow, draw right, move by shaft, flip the tip left. Undo the flip and open the editor.\n", stderr)
        func mark(_ step: Int) throws -> [ShapeMark] {
            try wait("arrow operation \(step)", timeout: 120) {
                guard let markup = quick.canvas?.document?.markup else { return false }
                return (try? markup.history().undoCount) == step
            }
            return quick.canvas!.document!.markup.marks
        }
        let initial = try mark(2)
        let moved = try mark(3)
        let flipped = try mark(4)
        guard initial.count == 2, moved.count == 2, flipped.count == 2, initial[0].rect != nil,
              initial[0] == moved[0], initial[0] == flipped[0],
              case .arrow(let a) = initial[1].geometry, case .arrow(let b) = moved[1].geometry,
              case .arrow(let c) = flipped[1].geometry, a.start != b.start, a.end != b.end,
              b.start.x < b.end.x, b.start == c.start, c.start.x > c.end.x,
              initial[1].style == flipped[1].style else { throw Failure("arrow movement or direction") }
        try wait("interactive arrow handoff", timeout: 90) { quick.window?.isVisible != true }
        let editor = try focusedCanvas()
        guard editor.document?.canRedo == true, editor.document?.markup.marks == moved else {
            throw Failure("expected the pending arrow flip in the editor")
        }
        fputs("Redo, delete the arrow, then close the editor.\n", stderr)
        try wait("arrow redo", timeout: 90) { editor.document?.canRedo == false }
        guard editor.document?.markup.marks == flipped, editor.document?.markup.selected == 1 else {
            throw Failure("missing ordered arrow redo")
        }
        try wait("arrow delete", timeout: 90) { editor.document?.markup.marks == [initial[0]] }
        try wait("arrow close", timeout: 90) { editor.window?.isVisible != true }
        print("PASS interactive arrow transfer, direction, order, style, redo, delete")
    }
}
