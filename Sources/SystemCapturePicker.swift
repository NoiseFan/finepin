import AppKit
import ImageIO
import UniformTypeIdentifiers

/// Target display information is frozen at the start of a full-screen
/// capture or the click in the system picker, before asynchronous PNG I/O.
struct CaptureDisplay {
    let id: CGDirectDisplayID
    let frame: CGRect
    let scale: CGFloat

    @MainActor
    static func at(_ point: CGPoint) -> Self? {
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
              let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else {
            return nil
        }
        return Self(id: id, frame: screen.frame, scale: screen.backingScaleFactor)
    }
}

@MainActor
final class SystemCapturePicker {
    enum Result {
        case cancelled, failed
        case selected(CGImage, CaptureDisplay, scale: CGFloat)
    }

    typealias Reply = @MainActor (Int32, CaptureDisplay?) -> Void
    typealias Launch = @MainActor ([String], @escaping Reply) throws -> @MainActor () -> Void
    private let launch: Launch
    private var directory: URL?
    private var stop: (@MainActor () -> Void)?

    init(launch: @escaping Launch = PickerProcess.launch) {
        self.launch = launch
    }

    func start(_ mode: ManualCapture.Picker, completion: @escaping (Result) -> Void) {
        guard directory == nil else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Finepin-\(UUID().uuidString)")
        let file = folder.appendingPathComponent("capture.png")
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false,
                                                     attributes: [.posixPermissions: 0o700])
            directory = folder
            let terminate = try launch(mode.arguments + [file.path]) { [weak self] status, display in
                guard let self, self.directory == folder else { return }
                let result = self.read(file, mode: mode, status: status, display: display)
                self.clear()
                completion(result)
            }
            if directory == folder { stop = terminate }
        } catch {
            clear()
            completion(.failed)
        }
    }

    func cancel() {
        let terminate = stop
        clear()
        terminate?()
    }

    private func clear() {
        stop = nil
        guard let folder = directory else { return }
        directory = nil
        do { try FileManager.default.removeItem(at: folder) }
        catch { NSLog("Finepin: failed to remove temporary capture") }
    }

    private func read(_ file: URL, mode: ManualCapture.Picker, status: Int32, display: CaptureDisplay?) -> Result {
        // The interactive utility exits with no file when the user presses Esc.
        if status == 1, !FileManager.default.fileExists(atPath: file.path) { return .cancelled }
        guard status == 0, let display, let data = try? Data(contentsOf: file),
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return .failed }
        let info = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let dpi = info?[kCGImagePropertyDPIWidth] as? CGFloat
        // PNG records pixels per metre as an integer. Normalize round-off
        // from that conversion for 1x and 2x captures.
        let measured = dpi.map { $0 / 72 } ?? display.scale
        let normalized = abs(measured.rounded() - measured) < 0.001 ? measured.rounded() : measured
        let scale = (1...4).contains(normalized) ? normalized : display.scale
        guard mode == .window else { return .selected(image, display, scale: scale) }
        guard let canvas = FinepinWindowCapturePlan.makeCanvas(width: image.width, height: image.height) else {
            return .failed
        }
        canvas.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        guard let opaque = canvas.makeImage() else { return .failed }
        return .selected(opaque, display, scale: scale)
    }
}

/// Keep the native interaction independent of the app's event loop. Only
/// observe the display of the selection gesture while the picker owns input.
@MainActor private final class PickerProcess {
    private let process = Process()
    private var monitor: Any?
    private var selection: CaptureDisplay?

    static func launch(_ arguments: [String], reply: @escaping SystemCapturePicker.Reply) throws -> @MainActor () -> Void {
        let picker = PickerProcess()
        try picker.begin(arguments, reply: reply)
        return { picker.cancel() }
    }

    private func begin(_ arguments: [String], reply: @escaping SystemCapturePicker.Reply) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        process.terminationHandler = { [weak self] task in
            let status = task.terminationStatus
            Task { @MainActor in
                guard let self else { return }
                self.stopObserving()
                reply(status, self.selection ?? CaptureDisplay.at(NSEvent.mouseLocation))
            }
        }
        try process.run()
        monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] event in
            guard let self, self.process.isRunning, self.selection == nil else { return }
            let point = event.window?.convertPoint(toScreen: event.locationInWindow) ?? event.locationInWindow
            self.selection = CaptureDisplay.at(point)
        }
    }

    private func stopObserving() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
    }

    private func cancel() {
        stopObserving()
        if process.isRunning { process.terminate() }
    }
}
