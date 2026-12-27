import AppKit
import UniformTypeIdentifiers

@MainActor
final class RegionCaptureController: NSObject {
    private var process: Process?

    @objc func captureRegion() {
        guard process == nil else { return }

        let panel = NSSavePanel()
        panel.title = String(localized: "capture.save.title")
        panel.nameFieldStringValue = defaultFilename()
        panel.allowedContentTypes = [.png]
        panel.canCreateDirectories = true
        panel.begin { [weak self] response in
            guard response == .OK, let url = panel.url else { return }
            self?.startCapture(to: url)
        }
    }

    private func startCapture(to url: URL) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        process.arguments = ["-x", "-i", "-s", url.path]
        process.terminationHandler = { [weak self] process in
            Task { @MainActor in
                guard let self, self.process === process else { return }
                self.process = nil
                let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
                if process.terminationStatus != 0 || size == 0 {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }

        do {
            try process.run()
            self.process = process
        } catch {
            NSLog("Finepin: failed to start region capture: \(error)")
        }
    }

    private func defaultFilename() -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd-HHmmss"
        return "Finepin-\(formatter.string(from: Date())).png"
    }
}
