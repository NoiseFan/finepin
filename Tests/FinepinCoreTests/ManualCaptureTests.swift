import Foundation
import Testing
@testable import FinepinCore

struct ManualCaptureTests {
    @Test func routesAndPickerOptions() {
        #expect(ManualCapture.region.route(to: .quickActions) == .regionOverlay)
        #expect(ManualCapture.region.route(to: .editor) == .picker(.region))
        for destination in ManualCapture.Destination.allCases {
            #expect(ManualCapture.window.route(to: destination) == .picker(.window))
            #expect(ManualCapture.fullScreen.route(to: destination) == .display)
        }
        #expect(ManualCapture.Picker.window.arguments == ["-i", "-x", "-t", "png", "-w", "-W"])
        #expect(ManualCapture.Picker.region.arguments == ["-i", "-x", "-t", "png", "-s"])
    }

    @Test func defaultAndReopenedDestination() throws {
        let suite = "dev.finepin.test.destination." + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let prefs = CaptureDestinationPreferences(defaults)
        #expect(prefs.destination == .quickActions)
        defaults.set("unknown", forKey: "capture.destination")
        #expect(prefs.destination == .quickActions)
        #expect(defaults.string(forKey: "capture.destination") == "unknown")
        prefs.destination = .editor
        #expect(CaptureDestinationPreferences(defaults).destination == .editor)
        prefs.destination = .quickActions
        #expect(CaptureDestinationPreferences(defaults).destination == .quickActions)
    }
}
