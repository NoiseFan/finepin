import AppKit

extension RegionToolbarSmoke {
    static var pins: [StaticPinWindow] {
        NSApp.windows.compactMap { $0 as? StaticPinWindow }.filter(\.isVisible)
    }

    static func pinButton(_ view: SelectionOverlayView) throws -> NSButton {
        guard let button = view.subviews.first(where: { $0.accessibilityIdentifier() == "pin.create" }) as? NSButton,
              button.frame.size == CGSize(width: 32, height: 32), button.image?.size == CGSize(width: 24, height: 24),
              button.toolTip == String(localized: "pin.create"), button.isEnabled, !button.isHidden,
              button.frame.minX == view.selection!.maxX + 8, button.frame.maxY == view.selection!.maxY,
              view.hitTest(CGPoint(x: button.frame.midX, y: button.frame.midY)) === button else {
            throw Failure("missing or misplaced pin action")
        }
        return button
    }

    static func pinKey(_ code: UInt16, in window: NSWindow, flags: NSEvent.ModifierFlags = []) -> NSEvent {
        let value = code == 17 ? "t" : (code == 13 ? "w" : "\u{1b}")
        return NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0,
                                windowNumber: window.windowNumber, context: nil, characters: value,
                                charactersIgnoringModifiers: value, isARepeat: false, keyCode: code)!
    }

    static func repinButton(_ canvas: EditorCanvas) throws -> NSButton {
        guard let host = canvas.superview else { throw Failure("missing editor view") }
        host.layoutSubtreeIfNeeded()
        let bars = host.subviews.compactMap { $0 as? ShotToolbar }.sorted { $0.frame.minY > $1.frame.minY }
        guard bars.count == 2, bars[0].frame.minY >= canvas.frame.maxY,
              bars[1].frame.maxY < canvas.frame.minY else { throw Failure("repin toolbar placement") }
        let buttons = bars[0].subviews.compactMap { $0 as? NSButton }
        guard buttons.suffix(3).map({ $0.accessibilityIdentifier() }) == ["pin.again", "undo", "redo"],
              bars[1].subviews.compactMap({ ($0 as? NSButton)?.accessibilityIdentifier() })
                == ["output.save", "output.saveAs", "output.copy"] else { throw Failure("wrong repin toolbar") }
        return buttons[buttons.count - 3]
    }

    static func verifyPin(_ pin: StaticPinWindow, source: CGImage, crop: CGRect, layers: [(CGRect, Int)]) throws {
        guard let view = pin.contentView as? PinSurface, view.image.width == Int(crop.width),
              view.image.height == Int(crop.height), pin.isVisible, pin.level == .floating,
              !pin.hidesOnDeactivate, !pin.styleMask.contains(.titled) else { throw Failure("pin window or bitmap") }
        let expected = MosaicReference.expected(source, crop: crop, layers: layers)
        let actual = MosaicReference.pixels(view.image)
        guard MosaicReference.differences(actual, expected) == 0 else { throw Failure("pin did not match expected pixels") }
    }

    static func exercisePins(_ controller: RegionCaptureController, board: NSPasteboard, folder: URL,
                             interactive: Bool) throws {
        let image = MosaicReference.pattern(640, 420)
        let initialCount = board.changeCount
        let before = Set(try files(in: folder))
        let view = try selectedOverlay(controller, fixture: image)
        let crop = view.selectedPixels!
        let target = view.window!.convertToScreen(view.selection!)
        try mosaicButton(view).performClick(nil)
        view.layoutSubtreeIfNeeded()
        let canvas = view.canvas!
        try draw(canvas, from: CGPoint(x: 32, y: 20), to: CGPoint(x: 152, y: 92))
        try draw(canvas, from: CGPoint(x: 214, y: 120), to: CGPoint(x: 84, y: 55))
        canvas.onAction?(.undo)
        guard canvas.document?.canRedo == true else { throw Failure("pin prerequisite redo") }
        let button = try pinButton(view)
        try capturePreview(view, key: "FINEPIN_PIN_PREVIEW")
        if interactive {
            fputs("Click the round pin, move the preview, zoom and select Unpin.\n", stderr)
            try wait("click static pin", timeout: 120) { !pins.isEmpty }
        } else { button.performClick(nil) }
        guard let first = pins.first, pins.count == 1, view.window?.isVisible != true else {
            throw Failure("single pin handoff")
        }
        let mask = CGRect(x: crop.minX + 32, y: crop.minY + 20, width: 120, height: 72)
        try verifyPin(first, source: image, crop: crop, layers: [(mask, 16)])
        guard first.frame == target, first.placement.percent == 100, first.document.canRedo else {
            throw Failure("pin placement, scale or redo")
        }
        button.performClick(nil)
        guard pins.count == 1 else { throw Failure("stale pin duplicate") }
        print("PASS static pin geometry, titleless floating window, source pixels, no selection feedback, stale click ignored")

        if interactive {
            if ProcessInfo.processInfo.environment["FINEPIN_CHECK_PIN_DELTA"] == "1" {
                fputs("Drag (65,92) to (144,123), reverse, then repeat the first drag.\n", stderr)
                for dx in [79, 0, 79] {
                    let expected = target.offsetBy(dx: CGFloat(dx), dy: dx == 0 ? 0 : -31)
                    try wait("expected drag frame \(expected)", timeout: 60) { first.frame == expected }
                    guard first.placement.step == 10, first.placement.frame == expected else {
                        throw Failure("drag event did not preserve scale or frame")
                    }
                    print("PASS actual pointer drag at 100 percent frame=\(expected)")
                }
            } else {
                try wait("interactive movement at 100 percent", timeout: 120) {
                    first.placement.step == 10 && first.frame.origin != target.origin
                }
            }
            try wait("interactive unpin", timeout: 120) { !first.isVisible }
        } else {
            try exercisePinControls(first)
            first.editPin()
        }
        let editor = try focusedCanvas()
        let placement = first.placement
        print("unpin first frame=\(first.frame) model=\(placement.frame)")
        guard !first.isVisible, placement.frame != target, placement.step != 10,
              editor.document?.handoff?.source == .pin, editor.document?.handoff?.destination == .editor,
              editor.document?.handoff?.focus == .canvas,
              editor.document?.canRedo == true, editor.document?.markup.marks == first.document.markup.marks,
              editor.document?.offset == crop.origin, editor.document?.mosaic.image === image else {
            throw Failure("unpin lost original document or placement")
        }
        let repin = try repinButton(editor)
        try capturePreview(editor.superview!, key: "FINEPIN_REPIN_PREVIEW")
        if interactive {
            fputs("Redo the second mosaic and click Pin Again.\n", stderr)
            try wait("interactive repin", timeout: 120) { !pins.isEmpty && editor.window?.isVisible != true }
        } else {
            editor.onAction?(.redo)
            repin.performClick(nil)
        }
        let second = CGRect(x: crop.minX + 84, y: crop.minY + 55, width: 130, height: 65)
        print("repin restored frame=\(String(describing: pins.first?.frame)) model=\(String(describing: pins.first?.placement.frame))")
        guard let restored = pins.first, pins.count == 1, restored.placement == placement,
              restored.frame == first.frame, restored.frame == placement.frame,
              editor.window?.isVisible != true else { throw Failure("repin failed to restore frame") }
        try verifyPin(restored, source: image, crop: crop, layers: [(mask, 16), (second, 16)])
        print("PASS unpin, redo, top re-pin, restored position and scale, full 36864-pixel oracle")
        if interactive {
            fputs("Close the restored pin.\n", stderr)
            try wait("interactive close", timeout: 120) { pins.isEmpty }
        } else { restored.closePin() }
        try pinMultiple(controller, image: image)
        try pinHoverBoundaries()
        try pinFailures(controller, image: image)
        try pinDraftAndMaskedHistory(controller, image: image)
        try pinCancelledHandoff(controller, image: image)
        if !CGPreflightScreenCaptureAccess() {
            print("BLOCKED overlap pixel capture requires Screen Recording for the AppKit test host")
        }
        guard pins.isEmpty, board.changeCount == initialCount, Set(try files(in: folder)) == before else {
            throw Failure("pin touched pasteboard or files")
        }
        print("PASS static pin operations left files and private pasteboard unchanged")
    }

    static func exercisePinControls(_ pin: StaticPinWindow) throws {
        let surface = pin.contentView!
        let controls = surface.subviews.compactMap { $0 as? PinControls }.first!
        pin.setHovered(true)
        try wait("pin hover") { controls.alphaValue == 1 }
        guard controls.close.frame.size == CGSize(width: 32, height: 32),
              controls.edit.image?.size == CGSize(width: 26, height: 26),
              surface.hitTest(CGPoint(x: 22, y: surface.bounds.height - 22)) === controls.close else {
            throw Failure("hover control hit test")
        }
        try capturePreview(surface, key: "FINEPIN_PIN_WINDOW_PREVIEW")
        let initial = pin.frame
        func pointEvent(_ kind: NSEvent.EventType, _ point: CGPoint) -> NSEvent {
            NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                               windowNumber: pin.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        let down = CGPoint(x: 65, y: 52)
        let drag = CGPoint(x: 144, y: 21)
        surface.mouseDown(with: pointEvent(.leftMouseDown, down))
        surface.mouseDragged(with: pointEvent(.leftMouseDragged, drag))
        surface.mouseUp(with: pointEvent(.leftMouseUp, down))
        guard pin.frame == initial.offsetBy(dx: 79, dy: -31) else {
            throw Failure("pointer delta +79,-31 moved \(initial) to \(pin.frame)")
        }
        surface.mouseDown(with: pointEvent(.leftMouseDown, drag))
        surface.mouseDragged(with: pointEvent(.leftMouseDragged, down))
        surface.mouseUp(with: pointEvent(.leftMouseUp, drag))
        guard pin.frame == initial else { throw Failure("reverse pointer drag did not return to origin") }
        let anchor = CGPoint(x: initial.midX, y: initial.midY)
        let destination = CGPoint(x: anchor.x + 60, y: anchor.y + 32)
        pin.startDrag(at: anchor)
        pin.scroll(2, precise: false, begin: true, anchor: anchor)
        pin.drag(to: destination)
        pin.finishDrag()
        guard pin.placement.step == 10, pin.frame == initial.offsetBy(dx: 60, dy: 32) else {
            throw Failure("drag or drag priority")
        }
        pin.scroll(1, precise: false, begin: true, anchor: destination)
        pin.scroll(1, precise: false, begin: true, anchor: destination)
        pin.scroll(-1, precise: false, begin: true, anchor: destination)
        guard pin.placement.step == 11 else { throw Failure("wheel step") }
        pin.magnify(by: 0.04, phase: .began, pointer: destination)
        pin.magnify(by: 0.07, phase: .changed, pointer: .zero)
        pin.magnify(by: 0, phase: .ended, pointer: .zero)
        guard pin.placement.step == 12, abs(pin.placement.frame.midX - destination.x) < 0.001 else {
            throw Failure("pinch start anchor")
        }
        let menu = pin.actionMenu()
        guard menu.items.map(\.keyEquivalent) == ["w", "t", "", "", "", ""],
              menu.items.suffix(3).map(\.tag) == [5, 10, 15] else { throw Failure("pin menu grouping") }
        menu.performActionForItem(at: 5)
        guard pin.placement.step == 15 else { throw Failure("150 percent preset") }
        pin.keyDown(with: pinKey(53, in: pin))
        guard pin.isVisible else { throw Failure("Escape closed pin") }
        print("PASS pin hover actions, movement, wheel and pinch handler, context presets, Escape")
    }
}

extension RegionToolbarSmoke {
    static func pinMultiple(_ controller: RegionCaptureController, image: CGImage) throws {
        let firstView = try selectedOverlay(controller, fixture: image)
        firstView.keyDown(with: pinKey(17, in: firstView.window!))
        guard let first = pins.first else { throw Failure("region T route") }
        let original = first.frame
        let overlay = try selectedOverlay(controller, reversed: true)
        let crop = overlay.selectedPixels!
        guard first.isVisible, first.frame == original else { throw Failure("next capture moved pin") }
        try pinButton(overlay).performClick(nil)
        guard pins.count == 2, let second = pins.first(where: { $0 !== first }) else { throw Failure("second pin") }
        guard second.frame == first.frame, first.captureWindowIDs.isDisjoint(with: second.captureWindowIDs),
              !first.captureWindowIDs.isEmpty, !second.captureWindowIDs.isEmpty else { throw Failure("pin window IDs") }
        try verifyPin(second, source: overlay.image, crop: crop, layers: [])
        try verifyPin(first, source: image, crop: crop, layers: [])
        guard MosaicReference.pixels(first.document.image) != MosaicReference.pixels(second.document.image) else {
            throw Failure("overlap test needs two different fixtures")
        }
        print("PASS two overlapping pins retained distinct synthetic frozen inputs and window IDs")
        let offset = CGPoint(x: second.frame.minX + 64, y: second.frame.minY + 36)
        second.scroll(5, precise: false, begin: true, anchor: offset)
        guard first.frame == original, second.frame == CGRect(x: original.minX - 32, y: original.minY - 18,
                                                              width: 384, height: 216) else {
            throw Failure("off-center wheel anchor moved or reached the other pin")
        }
        second.scroll(-5, precise: false, begin: true, anchor: offset)
        guard second.frame == original else { throw Failure("reverse wheel anchor") }
        let center = CGPoint(x: second.frame.midX, y: second.frame.midY)
        second.startDrag(at: center)
        second.drag(to: CGPoint(x: center.x + 100, y: center.y + 10))
        second.finishDrag()
        let moved = second.frame
        let initialAnchor = CGPoint(x: moved.minX + 64, y: moved.minY + 36)
        second.magnify(by: 0.01, phase: .began, pointer: initialAnchor)
        second.magnify(by: 0.5, phase: .changed, pointer: original.origin)
        second.magnify(by: 0, phase: .ended, pointer: original.origin)
        guard first.frame == original, second.frame == CGRect(x: moved.minX - 32, y: moved.minY - 18,
                                                              width: 384, height: 216) else {
            throw Failure("pinch moved to another pin or replaced the starting anchor")
        }
        print("PASS off-center wheel and pinch handler anchors, other pin stayed in place")
        second.keyDown(with: pinKey(17, in: second))
        let editing = try focusedCanvas()
        first.editPin()
        guard first.isVisible, first.frame == original, !first.editing, !second.isVisible,
              editing.window?.isVisible == true else { throw Failure("busy editor stole another pin") }
        editing.window?.close()
        first.actionMenu().performActionForItem(at: 1)
        let resumed = try focusedCanvas()
        try repinButton(resumed).performClick(nil)
        guard let result = pins.first, result.frame == original else { throw Failure("busy retry") }
        _ = result.performKeyEquivalent(with: pinKey(13, in: result, flags: .command))
        guard pins.isEmpty else { throw Failure("Cmd+W") }
        let regular = try selectedOverlay(controller)
        try controls(regular)[1].performClick(nil)
        let ordinary = try focusedCanvas()
        _ = try editorButtons(ordinary)
        guard ordinary.document?.handoff?.source == .quickActions else { throw Failure("wrong ordinary source") }
        ordinary.window?.close()
        print("PASS two independent pins, region T, unpin T and context menu, busy retry, Cmd+W, ordinary editor without repin")
    }

    static func pinFailures(_ controller: RegionCaptureController, image: CGImage) throws {
        let view = try selectedOverlay(controller, fixture: image)
        let crop = view.selectedPixels!
        let button = try pinButton(view)
        try mosaicButton(view).performClick(nil)
        view.layoutSubtreeIfNeeded()
        var fail = true
        let source = MosaicSource(image: image, capacity: 0) { fail ? nil : MosaicSource.sample($0, block: $1) }
        var doc = EditorDocument(crop: view.canvas!.document!.image, mosaic: source, offset: crop.origin)
        let mask = CGRect(x: 24, y: 24, width: 100, height: 80)
        doc.markup.commit(ShapeMark(mosaic: mask, block: 16), replacing: nil)
        view.canvas!.document = doc
        button.performClick(nil)
        try wait("pin render failure") { view.window?.attachedSheet?.isVisible == true }
        guard pins.isEmpty, view.window?.isVisible == true, view.canvas?.document?.canUndo == true else {
            throw Failure("a failed pin exposed a raw image")
        }
        fail = false
        view.window?.attachedSheet?.defaultButtonCell?.performClick(nil)
        try wait("dismiss pin failure") { view.window?.attachedSheet == nil }
        button.performClick(nil)
        guard let pin = pins.first else { throw Failure("pin retry") }
        let global = mask.offsetBy(dx: crop.minX, dy: crop.minY)
        try verifyPin(pin, source: image, crop: crop, layers: [(global, 16)])
        pin.editPin()
        let editor = try focusedCanvas()
        let repin = try repinButton(editor)
        fail = true
        repin.performClick(nil)
        try wait("repin render failure") { editor.window?.attachedSheet?.isVisible == true }
        guard pins.isEmpty, editor.window?.isVisible == true, editor.document?.canUndo == true else {
            throw Failure("repin failure lost source")
        }
        fail = false
        editor.window?.attachedSheet?.defaultButtonCell?.performClick(nil)
        try wait("dismiss repin failure") { editor.window?.attachedSheet == nil }
        repin.performClick(nil)
        guard let retried = pins.first else { throw Failure("repin retry") }
        try verifyPin(retried, source: image, crop: crop, layers: [(global, 16)])
        retried.actionMenu().performActionForItem(at: 0)
        guard pins.isEmpty else { throw Failure("context Close") }
        print("PASS injected pin and re-pin render failures retained source, no raw image, successful retries")
    }
}

extension RegionToolbarSmoke {
    static func pinDraftAndMaskedHistory(_ controller: RegionCaptureController, image: CGImage) throws {
        let view = try selectedOverlay(controller, fixture: image)
        let button = try pinButton(view)
        try mosaicButton(view).performClick(nil)
        view.layoutSubtreeIfNeeded()
        let canvas = view.canvas!
        try draw(canvas, from: CGPoint(x: 12, y: 20), to: CGPoint(x: 54, y: 90))
        try draw(canvas, from: CGPoint(x: 96, y: 30), to: CGPoint(x: 160, y: 90))
        let crop = view.selectedPixels!
        let selection = view.selection!
        let window = view.window!
        func resize(_ kind: NSEvent.EventType, _ dx: CGFloat) -> NSEvent {
            let point = CGPoint(x: selection.minX + dx, y: selection.midY)
            return NSEvent.mouseEvent(with: kind, location: point, modifierFlags: [], timestamp: 0,
                                      windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!
        }
        view.mouseDown(with: resize(.leftMouseDown, 0))
        view.mouseDragged(with: resize(.leftMouseDragged, 69))
        view.mouseUp(with: resize(.leftMouseUp, 69))
        view.layoutSubtreeIfNeeded()
        canvas.onAction?(.undo)
        canvas.keyDown(with: pinKey(17, in: window, flags: .command))
        guard pins.isEmpty else { throw Failure("Cmd+T leaked through pin shortcut") }
        canvas.keyDown(with: pinKey(17, in: window))
        let clipped = CGRect(x: crop.minX + 69, y: crop.minY, width: crop.width - 69, height: crop.height)
        guard let pin = pins.first, pin.document.canRedo, pin.document.markup.marks.count == 1,
              pin.document.markup.marks[0].hiddenByCrop(clipped.size) else { throw Failure("hidden mark handoff") }
        try verifyPin(pin, source: image, crop: clipped, layers: [])
        pin.editPin()
        let canvas2 = try focusedCanvas()
        canvas2.onAction?(.redo)
        try repinButton(canvas2).performClick(nil)
        guard let next = pins.first, next.document.markup.marks.count == 2 else { throw Failure("hidden mark redo") }
        let mask = CGRect(x: crop.minX + 96, y: crop.minY + 30, width: 64, height: 60)
        try verifyPin(next, source: image, crop: clipped, layers: [(mask, 16)])
        next.close()
        button.performClick(nil)
        guard pins.isEmpty else { throw Failure("replayed old pin action") }
        print("PASS markup T, Cmd+T ignored, hidden mosaic and redo after nonaligned crop, fresh pin pixels")

        let text = try selectedOverlay(controller, fixture: image)
        let create = try pinButton(text)
        let toolbar = text.subviews.compactMap { $0 as? ShotToolbar }.first!
        let textButton = toolbar.subviews.compactMap { $0 as? NSButton }.first { $0.accessibilityIdentifier() == "tool.text" }!
        textButton.performClick(nil)
        text.layoutSubtreeIfNeeded()
        try clickTextCanvas(text.canvas!, at: CGPoint(x: 16, y: 18))
        let field = text.canvas!.textInput!
        let automatic = NSRange(location: NSNotFound, length: 0)
        field.keyDown(with: pinKey(17, in: field.window!))
        guard pins.isEmpty, field.string == "t" else { throw Failure("T did not type into active draft") }
        field.setMarkedText("input", selectedRange: NSRange(location: 5, length: 0), replacementRange: automatic)
        create.performClick(nil)
        guard pins.isEmpty, field.hasMarkedText(), text.window?.isVisible == true else {
            throw Failure("pin consumed marked text")
        }
        field.insertText("est", replacementRange: automatic)
        create.performClick(nil)
        guard let draft = pins.first, draft.document.markup.marks.first?.text?.content == "test",
              draft.document.canUndo else { throw Failure("pin lost final text") }
        draft.editPin()
        let textEditor = try focusedCanvas()
        try clickTextCanvas(textEditor, at: CGPoint(x: 20, y: 70))
        let input = textEditor.textInput!
        input.insertText("new", replacementRange: automatic)
        try repinButton(textEditor).performClick(nil)
        guard let textPin = pins.first, textPin.document.markup.marks.compactMap({ $0.text?.content }) == ["test", "new"]
        else { throw Failure("re-pin lost pending text") }
        textPin.close()
        print("PASS T typed in draft, marked text blocks pinning, confirmed drafts commit at both entries")
    }

    static func pinCancelledHandoff(_ controller: RegionCaptureController, image: CGImage) throws {
        let view = try selectedOverlay(controller, fixture: image)
        try pinButton(view).performClick(nil)
        let old = pins.first!
        old.editPin()
        guard let pending = NSApp.windows.first(where: { $0.identifier?.rawValue == "screenshot.editor" && $0.isVisible }) else {
            throw Failure("missing pending editor")
        }
        pending.close()
        guard old.isVisible, !old.editing else { throw Failure("early close lost source") }
        old.editPin()
        let recovered = try focusedCanvas()
        guard !old.isVisible, recovered.document?.image.width == 256 else { throw Failure("retry after early close") }
        try repinButton(recovered).performClick(nil)
        guard let next = pins.first else { throw Failure("pending close re-pin") }
        next.editPin()
        next.close()
        let after = try selectedOverlay(controller, fixture: image)
        try pinButton(after).performClick(nil)
        try wait("stale callback drained") { NSApp.windows.allSatisfy { $0.identifier?.rawValue != "screenshot.editor" || !$0.isVisible } }
        guard pins.count == 1, let survivor = pins.first, survivor !== next else { throw Failure("stale pin callback") }
        survivor.close()
        print("PASS early close retained pin for retry, closing source cancelled pending editor without stale takeover")
    }
}

extension RegionToolbarSmoke {
    static func pinHoverBoundaries() throws {
        guard let screen = NSScreen.main else { throw Failure("screen required") }
        let visible = screen.visibleFrame
        let doc = EditorDocument(crop: MosaicReference.pattern(140, 140), scale: 2)
        let rect = CGRect(x: visible.midX - 35, y: visible.midY - 35, width: 70, height: 70)
        let placement = PinPlacement(selection: rect, visible: visible)
        guard let pin = StaticPinWindow(document: doc, placement: placement, screen: screen), pin.present() else {
            throw Failure("compact pin")
        }
        defer { pin.close() }
        let surface = pin.contentView!
        let controls = surface.subviews.compactMap { $0 as? PinControls }.first!
        let anchor = CGPoint(x: rect.midX, y: rect.midY)
        pin.setHovered(true)
        try wait("compact hover") { controls.alphaValue == 1 }
        guard !controls.isHidden, controls.close.frame.minX == 2, controls.edit.frame.maxX == 68,
              surface.hitTest(CGPoint(x: 18, y: 50)) === controls.close else { throw Failure("70pt layout") }
        pin.scroll(-1, precise: false, begin: true, anchor: anchor)
        guard pin.placement.step == 9, controls.isHidden, pin.actionMenu().items.count == 6 else {
            throw Failure("small image hid menu or retained controls")
        }
        pin.scroll(1, precise: false, begin: true, anchor: anchor)
        guard !controls.isHidden else { throw Failure("controls missing after zoom back") }
        pin.startDrag(at: anchor)
        pin.drag(to: CGPoint(x: visible.midX, y: visible.maxY - 1))
        pin.finishDrag()
        pin.setHovered(true)
        try wait("detached panel") { controls.window !== pin && controls.window?.isVisible == true }
        guard let row = controls.window, visible.contains(row.frame), row.frame.maxY == pin.frame.minY,
              pin.captureWindowIDs.count == 2, row.contentView === controls else {
            throw Failure("edge controls outside screen or missing capture ID")
        }
        pin.setHovered(false)
        try wait("detach hidden") { !row.isVisible }
        pin.startDrag(at: CGPoint(x: pin.frame.midX, y: pin.frame.midY))
        pin.drag(to: anchor)
        pin.finishDrag()
        guard controls.window === pin, pin.captureWindowIDs.count == 1 else { throw Failure("detached controls remained") }
        print("PASS 70pt compact threshold, 63pt menu only, edge controls moved below in a separate filtered panel")
    }
}
