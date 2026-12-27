import AppKit
import CoreGraphics
import UniformTypeIdentifiers

@MainActor
final class RegionCaptureController: NSObject {
    private var process: Process?

    @objc func captureRegion() {
        guard process == nil else { return }
        guard hasScreenRecordingAccess() else { return }

        startCapture(to: temporaryCaptureURL())
    }

    private func hasScreenRecordingAccess() -> Bool {
        guard !CGPreflightScreenCaptureAccess() else { return true }

        let alert = NSAlert()
        alert.messageText = String(localized: "capture.permission.title")
        alert.informativeText = String(localized: "capture.permission.message")
        alert.addButton(withTitle: String(localized: "capture.permission.openSettings"))
        alert.addButton(withTitle: String(localized: "capture.permission.cancel"))
        if alert.runModal() == .alertFirstButtonReturn,
           let settingsURL = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(settingsURL)
        }
        return false
    }

    private func temporaryCaptureURL() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("Finepin-\(UUID().uuidString)")
            .appendingPathExtension("png")
    }

    private func startCapture(to url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-i", "-s", "-t", "png", url.path]
        process.terminationHandler = { [weak self] process in
            Task { @MainActor in
                guard let self, self.process === process else { return }
                self.process = nil
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                guard process.terminationStatus == 0, size > 0 else {
                    try? FileManager.default.removeItem(at: url)
                    return
                }
                self.presentSavePanel(for: url)
            }
        }

        self.process = process
        do {
            try process.run()
        } catch {
            self.process = nil
            try? FileManager.default.removeItem(at: url)
            NSLog("Finepin: failed to start region capture: \(error)")
        }
    }

    private func presentSavePanel(for captureURL: URL) {
        let panel = NSSavePanel()
        panel.title = String(localized: "capture.save.title")
        panel.nameFieldStringValue = defaultFilename()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            guard let self else {
                try? FileManager.default.removeItem(at: captureURL)
                return
            }
            guard response == .OK, let destinationURL = panel.url else {
                try? FileManager.default.removeItem(at: captureURL)
                return
            }
            self.saveCapture(from: captureURL, to: destinationURL)
        }
    }

    private func saveCapture(from captureURL: URL, to destinationURL: URL) {
        do {
            if FileManager.default.fileExists(atPath: destinationURL.path) {
                _ = try FileManager.default.replaceItemAt(destinationURL, withItemAt: captureURL)
            } else {
                try FileManager.default.moveItem(at: captureURL, to: destinationURL)
            }
        } catch {
            try? FileManager.default.removeItem(at: captureURL)
            NSLog("Finepin: failed to save region capture: \(error)")
        }
    }

    private func defaultFilename() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "Finepin-\(formatter.string(from: Date())).png"
    }
}
