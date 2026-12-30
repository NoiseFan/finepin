import Foundation

enum ManualCapture: String, CaseIterable {
    case region, window, fullScreen

    enum Destination: String, CaseIterable {
        case quickActions, editor
    }

    enum Route: Equatable {
        case regionOverlay
        case picker(Picker)
        case display
    }

    enum Picker: Equatable {
        case region, window

        var arguments: [String] {
            let selection = self == .window ? ["-w", "-W"] : ["-s"]
            return ["-i", "-x", "-t", "png"] + selection
        }
    }

    func route(to destination: Destination) -> Route {
        switch self {
        case .region: destination == .editor ? .picker(.region) : .regionOverlay
        case .window: .picker(.window)
        case .fullScreen: .display
        }
    }
}

struct CaptureDestinationPreferences {
    private let defaults: UserDefaults
    private let key = "capture.destination"

    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    var destination: ManualCapture.Destination {
        get {
            guard let raw = defaults.string(forKey: key) else { return .quickActions }
            return ManualCapture.Destination(rawValue: raw) ?? .quickActions
        }
        nonmutating set { defaults.set(newValue.rawValue, forKey: key) }
    }
}
