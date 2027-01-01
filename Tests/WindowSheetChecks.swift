import Foundation
import CoreGraphics

// No AppKit. The real controller methods are appended by test-window-sheet.sh.
@MainActor private enum NSEvent { static var mouseLocation = CGPoint.zero }

@MainActor private final class NSAlert {
    enum Response { case cancel, ok }
    let window = NSObject()
    var messageText = "", informativeText = ""
    var reply: ((Response) -> Void)?
    func addButton(withTitle: String) {}
    func beginSheetModal(for panel: SelectionOverlayPanel, completion: @escaping (Response) -> Void) {
        panel.presentations += 1
        panel.attachedSheet = window
        reply = completion
    }
}

private final class SelectionOverlayView {
    let displayID: UInt32
    let bounds = CGRect(x: 0, y: 0, width: 400, height: 300)
    var image: CGSize { bounds.size }
    var isSelectionSizeDisabled = false, windowSelectionMode = false, waiting = false
    var selectedWindowRects = [CGRect.zero]
    var hoveredWindowRect: CGRect? = .zero
    init(_ id: UInt32) { displayID = id }
    func updateWaitingState(hasSelection: Bool, selectingMultiple: Bool) {
        waiting = !hasSelection && !selectingMultiple
    }
}

@MainActor private final class SelectionOverlayPanel {
    let view: SelectionOverlayView
    let frame: CGRect
    var contentView: Any? { view }
    var attachedSheet: NSObject?
    var presentations = 0, cancellations = 0
    var blocksSelection = false, isVisible = true, isKeyWindow = false, acceptsFocus = true
    var firstResponder: SelectionOverlayView?
    var help: String?
    func accessibilityHelp() -> String? { help }
    func setAccessibilityHelp(_ text: String?) { help = text }
    init(_ id: UInt32, x: CGFloat) {
        view = SelectionOverlayView(id)
        frame = view.bounds.offsetBy(dx: x, dy: 0)
    }
    func endSheet(_ sheet: NSObject, returnCode: NSAlert.Response) {
        if attachedSheet === sheet && returnCode == .cancel { cancellations += 1 }
        attachedSheet = nil
    }
    func makeKey() { isKeyWindow = acceptsFocus }
    func makeFirstResponder(_ target: SelectionOverlayView) -> Bool {
        firstResponder = target
        return true
    }
    func convertPoint(fromScreen p: CGPoint) -> CGPoint { CGPoint(x: p.x - frame.minX, y: p.y) }
    func convertPoint(toScreen p: CGPoint) -> CGPoint { CGPoint(x: p.x + frame.minX, y: p.y) }
    func orderOut(_ sender: Any?) { isVisible = false }
}

private struct InactiveService {
    func stop() {}
    func cancel() {}
}

@main @MainActor private final class WindowSheetChecks {
    private typealias NSRunningApplication = Int
    private var panels = [SelectionOverlayPanel(1, x: -400), SelectionOverlayPanel(2, x: 0)]
    private var sessionActive: Bool { !panels.isEmpty }
    private var sessionToken = UUID()
    private var windowFailureAlert: NSAlert?
    private var windowCaptureTask: Task<Void, Never>?, snapshotTask: Task<Void, Never>?
    private var windowCaptureHelp: (panel: SelectionOverlayPanel, previous: String?, temporary: String)?
    private var captureSession = RegionCaptureSession()
    private var windowSelectionController: FinepinWindowSelectionController?
    private var windowEntries = [
        FinepinWindowTargets.Entry(id: 7, bounds: CGRect(x: 50, y: 50, width: 120, height: 100)),
        FinepinWindowTargets.Entry(id: 8, bounds: CGRect(x: -350, y: 50, width: 120, height: 100))
    ]
    private var listedIDs: [UInt32]? = [7, 8]
    private var windowListSnapshot: Any? {
        listedIDs?.map { [kCGWindowNumber as String: $0] }
    }
    private var selectedRect: CGRect?, magnifier: CGPoint?
    private var screenshots = 0, previews = 0
    private var regionOnly = false
    private let picker = InactiveService()
    private var scrolling: InactiveService?, pendingLive: InactiveService?
    private var savePanel: SelectionOverlayPanel?
    private var snapshots = [Int](), displaySnapshots = [Int](), displaySignatures = [Int]()
    private var request: Int?, originSettings: Int?, originApplication: Int?, selectedDisplay: Int?
    private var editor: Int?, windowActions: Int?
    private enum Update { case dragPreview }
    private struct Bitmap { let image = 0, outputScale = 1 }

    private init() {
        windowSelectionController = .init(targets: .init(frontToBack: windowEntries))
    }
    private func captureWindowImage(ids: Set<UInt32>, token: UUID) async -> Bitmap? {
        screenshots += 1
        return ids == [8] ? Bitmap() : nil
    }
    private func presentWindowPreview(_ image: Int, outputScale: Int, on display: UInt32) { previews += 1 }
    private func hideAllMagnifiers() { magnifier = nil }
    private func refreshMagnifier(at point: CGPoint) { magnifier = point }
    private func updateSelection(_ rect: CGRect, on panel: SelectionOverlayPanel?, update: Update? = nil) { selectedRect = rect }
    private func isExposedDesktopPoint(_ point: CGPoint, below panel: SelectionOverlayPanel) -> Bool { false }
    private func selectFullScreen(on panel: SelectionOverlayPanel) { selectedRect = panel.frame }

    private struct Failure: Error { let line: Int }
    private func check(_ value: Bool, line: Int = #line) throws {
        if !value { throw Failure(line: line) }
    }
    private func click(_ panel: SelectionOverlayPanel) {
        let point = CGPoint(x: 90, y: 90)
        beginWindowPointer(at: point, on: panel, shiftHeld: false)
        endWindowPointer(at: point, on: panel, shiftHeld: false)
    }
    private func drainCompletion() async {
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
    }

    private func recovery() async throws {
        let left = panels[0], right = panels[1]
        NSEvent.mouseLocation = CGPoint(x: -310, y: 90)
        click(right)
        try check(right.help == "capture.window.inProgress" && left.help == nil)
        await windowCaptureTask?.value
        try check(right.help == nil && left.help == nil)
        guard let alert = windowFailureAlert else { throw Failure(line: #line) }
        try check(right.attachedSheet === alert.window && left.blocksSelection && !acceptsSelectionInput)
        try check(panels.allSatisfy { $0.view.waiting && $0.view.selectedWindowRects.isEmpty && $0.view.hoveredWindowRect == nil })
        click(left)
        handleWindowCaptureFailure(on: 1)
        moveWindowPointer(to: .zero, on: left)
        try check(left.presentations == 0 && right.presentations == 1 && windowCaptureTask == nil && magnifier == nil)
        listedIDs = [8]
        right.attachedSheet = nil
        alert.reply?(.ok)
        NSEvent.mouseLocation = CGPoint(x: -299, y: 100)
        await drainCompletion()
        try check(acceptsSelectionInput && !left.blocksSelection && left.isKeyWindow && left.firstResponder === left.view)
        try check(magnifier == NSEvent.mouseLocation && windowSelectionController?.hoveredWindowID == 8)
        try check(left.view.hoveredWindowRect == CGRect(x: 50, y: 50, width: 120, height: 100))
        click(right)
        try check(windowCaptureTask == nil && right.help == nil && screenshots == 1 && previews == 0)
        click(left)
        try check(left.help == "capture.window.inProgress" && right.help == nil)
        await windowCaptureTask?.value
        try check(left.help == nil && right.help == nil)
        try check(screenshots == 2 && previews == 1 && windowFailureAlert == nil)
    }

    private func refreshAfterFailure() async throws {
        let panel = panels[1]
        let point = CGPoint(x: 90, y: 90)
        NSEvent.mouseLocation = point
        // Both windows cover the same point. Only the back window can produce a preview.
        let back = CGRect(x: 60, y: 60, width: 140, height: 120)
        windowEntries[1] = .init(id: 8, bounds: back)
        windowSelectionController = .init(targets: .init(frontToBack: windowEntries))
        click(panel)
        await windowCaptureTask?.value
        guard let alert = windowFailureAlert else { throw Failure(line: #line) }
        listedIDs = nil
        panel.attachedSheet = nil
        alert.reply?(.ok)
        await drainCompletion()
        try check(acceptsSelectionInput && panel.firstResponder === panel.view && previews == 0)

        listedIDs = [8]
        moveWindowPointer(to: point, on: panel)
        try check(windowSelectionController?.hoveredWindowID == 8 && panel.view.hoveredWindowRect == back)
        click(panel)
        await windowCaptureTask?.value
        try check(screenshots == 2 && previews == 1 && panel.presentations == 1)
    }

    private func emptyWindowList() throws {
        let panel = panels[1]
        let point = CGPoint(x: 90, y: 90)
        moveWindowPointer(to: point, on: panel)
        try check(windowSelectionController?.hoveredWindowID == 7)
        listedIDs = []
        moveWindowPointer(to: point, on: panel)
        try check(windowSelectionController?.hoveredWindowID == nil && panel.view.hoveredWindowRect == nil)
        listedIDs = [7, 8]
        click(panel)
        try check(windowCaptureTask == nil && selectedRect == nil)
    }

    private func helpRestoration() async throws {
        let left = panels[0], right = panels[1]
        left.help = "Original picker help"
        click(left)
        try check(left.help == "capture.window.inProgress")
        await windowCaptureTask?.value
        try check(left.help == "Original picker help")
        click(left)
        left.help = "Updated independently"
        await windowCaptureTask?.value
        try check(left.help == "Updated independently")
        right.help = "Other picker help"
        click(right)
        await windowCaptureTask?.value
        try check(right.help == "Other picker help" && windowFailureAlert != nil)
    }

    private func lateCallbacks() async throws {
        let right = panels[1]
        right.help = "Before cancellation"
        click(right)
        guard let pending = windowCaptureTask else { throw Failure(line: #line) }
        try check(right.help == "capture.window.inProgress")
        _ = clearSessionState()
        try check(right.help == "Before cancellation")
        right.help = "Changed after cancellation"
        let replacement = SelectionOverlayPanel(2, x: 0)
        replacement.help = "New session help"
        panels = [replacement]
        handleWindowAction(.confirmed([8], displayID: 2))
        guard let current = windowCaptureTask else { throw Failure(line: #line) }
        try check(replacement.help == "capture.window.inProgress")
        await pending.value
        try check(replacement.help == (windowCaptureTask == nil ? "New session help" : "capture.window.inProgress"))
        await current.value
        try check(right.help == "Changed after cancellation" && replacement.help == "New session help")
        try check(windowFailureAlert == nil && right.presentations == 0 && previews == 1)

        NSEvent.mouseLocation = CGPoint(x: 110, y: 110)
        handleWindowCaptureFailure(on: 2)
        guard let first = windowFailureAlert else { throw Failure(line: #line) }
        replacement.attachedSheet = nil
        first.reply?(.ok)
        try check(!acceptsSelectionInput)
        await drainCompletion()
        handleWindowCaptureFailure(on: 2)
        guard let second = windowFailureAlert else { throw Failure(line: #line) }
        first.reply?(.ok)
        await drainCompletion()
        try check(first !== second && windowFailureAlert === second && !acceptsSelectionInput)
        replacement.attachedSheet = nil
        second.reply?(.ok)
        _ = clearSessionState()
        let fresh = SelectionOverlayPanel(2, x: 0)
        panels = [fresh]
        await drainCompletion()
        try check(!fresh.isKeyWindow && fresh.firstResponder == nil && acceptsSelectionInput)
    }

    private func cancellation() async throws {
        let left = panels[0], right = panels[1], unrelated = NSObject()
        left.attachedSheet = unrelated
        handleWindowAction(.selectionFailed, on: left, confirmationDisplay: 2)
        guard let old = windowFailureAlert else { throw Failure(line: #line) }
        _ = clearSessionState()
        try check(left.attachedSheet === unrelated && left.cancellations == 0 && right.cancellations == 1)
        try check(windowFailureAlert == nil && panels.isEmpty)
        panels = [SelectionOverlayPanel(1, x: -400), SelectionOverlayPanel(2, x: 0)]
        handleWindowCaptureFailure(on: 1)
        guard let current = windowFailureAlert else { throw Failure(line: #line) }
        old.reply?(.cancel)
        await drainCompletion()
        try check(windowFailureAlert === current && panels[1].blocksSelection && !acceptsSelectionInput)
        panels[0].attachedSheet = nil
        panels[0].acceptsFocus = false
        NSEvent.mouseLocation = CGPoint(x: -310, y: 90)
        current.reply?(.ok)
        await drainCompletion()
        try check(acceptsSelectionInput && panels[0].firstResponder == nil && magnifier == nil)
    }

    static func main() async {
        do {
            let first = WindowSheetChecks(), second = WindowSheetChecks(), third = WindowSheetChecks()
            try await first.recovery()
            let transient = WindowSheetChecks(), empty = WindowSheetChecks()
            try await transient.refreshAfterFailure()
            try empty.emptyWindowList()
            try await second.cancellation()
            try await third.lateCallbacks()
            let help = WindowSheetChecks()
            try await help.helpRestoration()
            print("PASS offline sheet ownership, failed and empty window lists, reentry, focus, hover, magnifier, retry, cancellation and late callbacks")
        } catch {
            print("FAIL offline window sheet: \(error)")
            exit(1)
        }
    }
}
