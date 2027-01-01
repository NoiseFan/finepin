import AppKit
import ApplicationServices

extension RecoveryPicker {
    struct SheetGeometry {
        let sheet: AXUIElement
        let button: AXUIElement
        let frame: CGRect
        let bounds: CGRect

        func same(as other: Self) -> Bool {
            CFEqual(sheet, other.sheet) && CFEqual(button, other.button)
                && frame == other.frame && bounds == other.bounds
        }
    }

    // Only call this on the bound process and its enumerated children.
    // Hits, focus and reverse references are opaque equality tokens.
    private func requireOwner(_ node: AXUIElement) throws {
        var pid: pid_t = 0
        guard AXUIElementGetPid(node, &pid) == .success, pid == binding.pid else {
            throw RunnerError.desktopBlocked("sheet-tree-owner-unverified")
        }
    }

    private func equals(_ value: CFTypeRef?, _ known: AXUIElement) -> Bool {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return false }
        return CFEqual(value, known)
    }

    // The picker stays the only AXWindow. Inspect siblings even when a sheet
    // is present. A successful preview on this same picker must never pass.
    func pickerTree() throws -> (sheet: AXUIElement?, children: [AXUIElement]) {
        guard fixture.process.isRunning, fixture.process.processIdentifier == binding.pid else {
            throw RunnerError.desktopBlocked("sheet-original-process-lost")
        }
        try requireOwner(ax.application)
        try requireOwner(overlay)
        guard let windows = try ax.attribute(ax.application, kAXWindowsAttribute) as? [AXUIElement],
              windows.count == 1, CFEqual(windows[0], overlay) else {
            throw RunnerError.desktopBlocked("sheet-expected-original-picker-only")
        }
        return try pickerContents()
    }

    private func pickerContents() throws -> (sheet: AXUIElement?, children: [AXUIElement]) {
        guard try ax.role(overlay) == kAXWindowRole, try ax.onScreen(overlay) == binding.display else {
            throw RunnerError.desktopBlocked("sheet-expected-original-picker-only")
        }
        var sheet: AXUIElement?
        var seen = [AXUIElement]()
        func inspect(_ root: AXUIElement, depth: Int) throws {
            guard depth <= 8 else { throw RunnerError.desktopBlocked("picker-tree-depth") }
            for node in try ax.children(root, allowLeaf: true) {
                guard seen.count < 100, !seen.contains(where: { CFEqual($0, node) }) else {
                    throw RunnerError.desktopBlocked("picker-duplicate-or-large-tree")
                }
                try requireOwner(node)
                let role = try ax.role(node)
                if role == kAXSheetRole {
                    guard depth == 0, sheet == nil, !CFEqual(node, overlay),
                          pinnedSheet.map({ CFEqual($0.sheet, node) }) ?? true,
                          equals(try ax.attribute(node, kAXParentAttribute), overlay),
                          equals(try ax.attribute(node, kAXWindowAttribute), overlay) else {
                        throw RunnerError.desktopBlocked("sheet-attachment-or-identity-changed")
                    }
                    sheet = node
                    continue
                }
                seen.append(node)
                let id = try ax.attribute(node, kAXIdentifierAttribute, optional: true) as? String ?? ""
                guard role != kAXWindowRole, role != kAXImageRole, !id.hasPrefix("output."),
                      !id.hasPrefix("selection.") else {
                    throw RunnerError.assertionFailed("window-recovery unexpected-partial-preview")
                }
                try inspect(node, depth: depth + 1)
            }
        }
        try inspect(overlay, depth: 0)
        return (sheet, seen)
    }

    private func requireSession(_ before: [UInt32]) throws {
        try StatusItemMenuE2E.requireDesktop()
        _ = try fixture.recoveryGrid()
        guard fixture.process.processIdentifier == binding.pid, NSScreen.screens.count == 1,
              let screen = NSScreen.screens.first, screen.frame == binding.display,
              screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID == originalDisplay,
              screen.visibleFrame == pair.layout.visible, screen.backingScaleFactor == 1,
              CGDisplayBounds(originalDisplay) == binding.display, WindowRecoveryInput.idle(at: pair.overlap) else {
            throw RunnerError.desktopBlocked("sheet-display-or-input-changed")
        }
        try binding.requireCurrent()
        try verifyConfirmationInput(since: before)
    }

    // The measured failure sheet has exactly two labels and one direct
    // default button. Only descend via this verified attachment.
    private func geometry(of sheet: AXUIElement) throws -> SheetGeometry {
        let system = AXUIElementCreateSystemWide()
        guard let bounds = try ax.onScreen(sheet), binding.display.contains(bounds),
              try ax.attribute(ax.application, kAXFrontmostAttribute) as? Bool == true,
              equals(try ax.attribute(system, kAXFocusedApplicationAttribute), ax.application),
              equals(try ax.attribute(ax.application, kAXFocusedWindowAttribute), sheet) else {
            throw RunnerError.desktopBlocked("sheet-focus-or-bounds-lost")
        }
        let children = try ax.children(sheet)
        guard children.count == 3 else { throw RunnerError.desktopBlocked("sheet-expected-two-labels-and-OK") }
        var labels = [String](), labelFrames = [CGRect]()
        var buttons = [(AXUIElement, CGRect)]()
        for node in children {
            try requireOwner(node)
            guard equals(try ax.attribute(node, kAXParentAttribute), sheet),
                  let rect = try ax.onScreen(node), bounds.contains(rect),
                  try ax.children(node, allowLeaf: true).isEmpty else {
                throw RunnerError.desktopBlocked("sheet-child-not-visible-leaf")
            }
            for key in [kAXWindowAttribute, kAXTopLevelUIElementAttribute] {
                if let owner = try ax.attribute(node, key, optional: true),
                   !equals(owner, sheet), !equals(owner, overlay) {
                    throw RunnerError.desktopBlocked("sheet-child-window-conflict")
                }
            }
            switch try ax.role(node) {
            case kAXStaticTextRole:
                guard let value = try ax.attribute(node, kAXValueAttribute) as? String else {
                    throw RunnerError.desktopBlocked("sheet-label-unreadable")
                }
                labels.append(value)
                labelFrames.append(rect)
            case kAXButtonRole:
                buttons.append((node, rect))
            default:
                throw RunnerError.desktopBlocked("sheet-unexpected-child")
            }
        }
        guard let (button, frame) = buttons.first, buttons.count == 1,
              !labelFrames.contains(where: { $0.intersects(frame) }),
              pinnedSheet.map({ CFEqual($0.button, button) }) ?? true else {
            throw RunnerError.desktopBlocked("sheet-button-covered-or-replaced")
        }
        let ok = try ax.attribute(button, kAXTitleAttribute) as? String == "OK"
        let enabled = try ax.attribute(button, kAXEnabledAttribute) as? Bool == true
        var actions: CFArray?
        let pressable = AXUIElementCopyActionNames(button, &actions) == .success
            && (actions as? [String])?.contains(kAXPressAction) == true
        let isDefault = equals(try ax.attribute(sheet, kAXDefaultButtonAttribute), button)
        let appFocus = equals(try ax.attribute(ax.application, kAXFocusedUIElementAttribute), sheet)
        let systemFocus = equals(try ax.attribute(system, kAXFocusedUIElementAttribute), sheet)
        guard PostConfirmEvidence.failureSheet(labels: labels, buttons: buttons.count, ok: ok,
                                               enabled: enabled, pressable: pressable, defaultOK: isDefault,
                                               appFocus: appFocus, systemFocus: systemFocus) else {
            let text = PostConfirmEvidence.alertText(labels)
            throw RunnerError.desktopBlocked("sheet-content heading=\(text.heading) message=\(text.message)"
                + " ok=\(ok) enabled=\(enabled) pressable=\(pressable) default=\(isDefault)"
                + " appFocus=\(appFocus) systemFocus=\(systemFocus)")
        }
        return SheetGeometry(sheet: sheet, button: button, frame: frame, bounds: bounds)
    }

    @discardableResult
    func requireSheet(_ original: SheetGeometry) throws -> SheetGeometry {
        guard let before = inputStart else { throw RunnerError.desktopBlocked("sheet-missing-click") }
        try requireSession(before)
        guard let sheet = try pickerTree().sheet, CFEqual(sheet, original.sheet) else {
            throw RunnerError.desktopBlocked("sheet-original-verification-failed")
        }
        let current = try geometry(of: sheet)
        guard current.same(as: original), pinnedSheet.map({ current.same(as: $0) }) ?? true else {
            throw RunnerError.desktopBlocked("sheet-original-target-changed")
        }
        if pinnedSheet == nil {
            try requireIdleHelp("failure-sheet")
            pinnedSheet = current
            print("SHEET_BOUND attached=true heading=true message=true uniqueDefaultOK=true focus=both")
        }
        try verifyConfirmationInput(since: before)
        return current
    }

    private func physicalSample(_ geometry: SheetGeometry, prior: AlertSurface?) throws -> AlertSurface {
        let frame = geometry.frame
        let inset = frame.insetBy(dx: min(8, frame.width / 4), dy: min(8, frame.height / 4))
        let points = [CGPoint(x: frame.midX, y: frame.midY),
                      CGPoint(x: inset.minX, y: inset.minY), CGPoint(x: inset.minX, y: inset.maxY),
                      CGPoint(x: inset.maxX, y: inset.minY), CGPoint(x: inset.maxX, y: inset.maxY)]
        func numbers(below: Int = 0) -> [Int] {
            points.map { NSWindow.windowNumber(at: CGPoint(x: $0.x, y: binding.display.height - $0.y),
                                               belowWindowWithWindowNumber: below) }
        }
        func exact(_ scope: AXUIElement, _ point: CGPoint) -> Bool {
            var hit: AXUIElement?
            return AXUIElementCopyElementAtPosition(scope, Float(point.x), Float(point.y), &hit) == .success
                && hit.map { CFEqual($0, geometry.button) } == true
        }
        let picker = Int(binding.id)
        let top = numbers()
        if let prior {
            guard top.allSatisfy({ $0 == Int(prior.id) }) else {
                throw RunnerError.desktopBlocked("sheet-order-lost hits=not-run surface=not-run")
            }
        }
        let system = AXUIElementCreateSystemWide()
        var appHits = [Bool](), systemHits = [Bool]()
        for p in points {
            let local = exact(ax.application, p)
            let global = exact(system, p)
            guard local, global else {
                throw RunnerError.desktopBlocked("sheet-hit-lost app=\(local) system=\(global) surface=not-run")
            }
            appHits.append(local)
            systemHits.append(global)
        }
        let after = numbers()
        let uniform = Set(top).count == 1
        guard AlertHitPolicy.exact(app: appHits, system: systemHits), uniform, top == after,
              let first = top.first, first > 0, first != picker, let id = CGWindowID(exactly: first) else {
            throw RunnerError.desktopBlocked("sheet-hit uniform=\(uniform) unchanged=\(top == after) below=not-run surface=not-run")
        }
        guard prior == nil || prior?.id == id else {
            throw RunnerError.desktopBlocked("sheet-surface-replaced metadata=not-run")
        }
        // The stable top and both independent AX scopes agreed on all five
        // points. Read only this target, verifying the owner before geometry.
        guard let records = CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]],
              records.count == 1, let record = records.first,
              record[kCGWindowNumber as String] as? CGWindowID == id,
              record[kCGWindowOwnerPID as String] as? pid_t == binding.pid else {
            throw RunnerError.desktopBlocked("sheet-owner-unverified geometry=not-run")
        }
        guard record[kCGWindowIsOnscreen as String] as? Bool == true,
              let bounds = record[kCGWindowBounds as String] as? NSDictionary,
              let surfaceBounds = CGRect(dictionaryRepresentation: bounds),
              let level = record[kCGWindowLayer as String] as? Int else {
            throw RunnerError.desktopBlocked("sheet-surface-unavailable calibration=not-run")
        }
        let surface = AlertSurface(pid: binding.pid, id: id, layer: level,
                                   axBounds: geometry.bounds, surfaceBounds: surfaceBounds)
        guard surface.valid(pickerLayer: NSWindow.Level.screenSaver.rawValue, scale: fixture.scale, previous: prior) else {
            throw RunnerError.desktopBlocked("sheet-surface-unverified layer=\(level) ax=\(geometry.bounds) cg=\(surfaceBounds)")
        }
        let below = numbers(below: first)
        let final = numbers()
        guard AlertHitPolicy.surface(overlay: picker, previous: prior?.id, top: top, below: below, final: final) == id else {
            throw RunnerError.desktopBlocked("sheet-order below=\(below.allSatisfy { $0 == picker }) unchanged=\(final == top)")
        }
        return surface
    }

    private func lockAndRecheck(_ geometry: SheetGeometry, before: [UInt32]) throws {
        let start = DispatchTime.now().uptimeNanoseconds
        var state = SheetStability()
        for round in 1...4 {
            if round == 2 || round == 3 { RunLoop.current.run(until: Date().addingTimeInterval(0.06)) }
            try requireSheet(geometry)
            let first = try physicalSample(geometry, prior: state.candidate)
            let current = try requireSheet(geometry)
            if round == 4 { try expectEmpty() }
            let final = try physicalSample(geometry, prior: first)
            try verifyConfirmationInput(since: before)
            let elapsed = DispatchTime.now().uptimeNanoseconds - start
            let phase = state.observe(first: first, final: final, sameTarget: current.same(as: geometry), elapsed: elapsed)
            guard phase != .stop else { throw RunnerError.desktopBlocked("sheet-order-changed-or-deadline") }
            print("SHEET_VERIFY round=\(round) phase=\(phase) exactBoth=5/5 sameSurface=true pickerBelow=true")
        }
        guard state.phase == .ready else { throw RunnerError.desktopBlocked("sheet-prepress-incomplete") }
    }

    // No request to the busy candidate. expectEmpty() walks AXWindows, so
    // verify the held directory directly until the candidate can answer.
    func requirePendingSheetSafety(_ before: [UInt32]) throws {
        guard pinnedSheet == nil else { throw RunnerError.desktopBlocked("sheet-already-bound") }
        try requireSession(before)
        try fixture.verifyOutputDirectory()
        try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: [:], newName: nil)
        let system = AXUIElementCreateSystemWide()
        var front: CFTypeRef?
        guard AXUIElementSetMessagingTimeout(system, 0.25) == .success else {
            throw RunnerError.desktopBlocked("sheet-pending-system-timeout")
        }
        let status = AXUIElementCopyAttributeValue(system, kAXFocusedApplicationAttribute as CFString, &front)
        guard AXUIElementSetMessagingTimeout(system, 0) == .success, status == .success,
              equals(front, ax.application) || (NSApp.isActive && equals(front, AXUIElementCreateApplication(getpid()))) else {
            throw RunnerError.desktopBlocked("sheet-pending-system-focus-lost")
        }
        try verifyConfirmationInput(since: before)
    }

    // The sole retryable AX error is an unanswered first window-list read.
    // Once a sheet is seen, no error path can return to the loop.
    private func initialSheet(before: [UInt32]) throws -> SheetGeometry {
        if let pinnedSheet { return try requireSheet(pinnedSheet) }
        let deadline = DispatchTime.now().uptimeNanoseconds + 8_000_000_000
        var missed = 0
        while DispatchTime.now().uptimeNanoseconds < deadline {
            try requirePendingSheetSafety(before)
            let start = DispatchTime.now().uptimeNanoseconds
            guard start < deadline else { break }
            let timeout = min(0.25, Float(deadline - start) / 1_000_000_000)
            guard timeout >= 0.001, AXUIElementSetMessagingTimeout(ax.application, timeout) == .success else {
                throw RunnerError.desktopBlocked("sheet-initial-timeout-unavailable")
            }
            var value: CFTypeRef?
            let code = AXUIElementCopyAttributeValue(ax.application, kAXWindowsAttribute as CFString, &value)
            try requirePendingSheetSafety(before)
            if code == .cannotComplete && value == nil {
                missed += 1
                print("SHEET_WAIT attribute=AXWindows code=\(code.rawValue) mounted=not-read missed=\(missed)")
            } else {
                guard code == .success, let windows = value as? [AXUIElement],
                      windows.count == 1, CFEqual(windows[0], overlay) else {
                    throw RunnerError.desktopBlocked("sheet-initial-windows code=\(code.rawValue)")
                }
                try requireOwner(ax.application)
                try requireOwner(overlay)
                var sheet = try pickerContents().sheet
                let focus = try ax.attribute(ax.application, kAXFocusedWindowAttribute)
                // Mounting may have happened between the children and focus
                // reads. Only the original picker's tree can identify it.
                if sheet == nil && !equals(focus, overlay) {
                    sheet = try pickerContents().sheet
                }
                if let sheet {
                    guard equals(focus, sheet) else { throw RunnerError.desktopBlocked("sheet-mounted-focus-lost") }
                    let mounted = try geometry(of: sheet)
                    let bound = try requireSheet(mounted)
                    guard DispatchTime.now().uptimeNanoseconds < deadline else { break }
                    print("STEP_PASS name=postconfirm-sheet mounted=true initialCode=\(code.rawValue) missed=\(missed)")
                    return bound
                }
                guard equals(focus, overlay) else { throw RunnerError.desktopBlocked("sheet-initial-picker-focus-lost") }
            }
            let now = DispatchTime.now().uptimeNanoseconds
            guard now < deadline else { break }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: min(0.05, Double(deadline - now) / 1e9)))
        }
        throw RunnerError.desktopBlocked("postconfirm-sheet deadline=8s missed=\(missed)")
    }

    func dismissFailure() throws {
        guard let before = inputStart, closeTime != nil, pair.frontClosed else {
            throw RunnerError.desktopBlocked("sheet-missing-confirmed-close")
        }
        let bound = try initialSheet(before: before)
        try expectEmpty()
        try waitForClosedFront(.atSheet, before: before)
        try requireIdleHelp("before-sheet-dismiss")
        try lockAndRecheck(bound, before: before)
        let ok = bound.button
        guard AXUIElementSetMessagingTimeout(ok, 4) == .success else {
            throw RunnerError.desktopBlocked("sheet-OK-timeout-unavailable")
        }
        try verifyConfirmationInput(since: before)
        let press = AXUIElementPerformAction(ok, kAXPressAction as CFString)
        print("STEP_START name=sheet-dismiss-single-OK result=\(press.rawValue)")
        try ax.checkAccess(press, operation: "window-failure-OK")
        guard press == .success else {
            throw RunnerError.assertionFailed("dismiss-window-failure expected=AXPress actual=\(press.rawValue)")
        }
        try ax.wait("window-picker-restored", expected: "original-focused-picker-no-sheet-or-preview") { actual -> Void? in
            try requireSession(before)
            let tree = try pickerTree()
            actual = "attached=\(tree.sheet != nil)"
            guard tree.sheet == nil else { return nil }
            let focus = try ax.attribute(ax.application, kAXFocusedUIElementAttribute, optional: true)
            let local = equals(focus, overlay) || tree.children.contains(where: { equals(focus, $0) })
            let systemApp = try ax.attribute(AXUIElementCreateSystemWide(), kAXFocusedApplicationAttribute, optional: true)
            let front = equals(systemApp, ax.application) || (NSApp.isActive && equals(systemApp, AXUIElementCreateApplication(getpid())))
            let picker = try focused(overlay)
            actual += " pickerFocus=\(picker) focusedElementInPicker=\(local) controlledFront=\(front)"
            guard picker, local, front else { return nil }
            return ()
        }
        pinnedSheet = nil
    }
}
