import CoreGraphics

/// Captured with the frozen display. Identity and geometry must still match
/// at startup and immediately before each frame leaves the producer.
struct PinDisplaySignature: Equatable {
    let id: CGDirectDisplayID
    let frame: CGRect
    let scale: CGFloat
    let pixels: CGSize
    let rotation: Double
    let mode: Int32
}

/// A cancelled asynchronous start can still succeed. Only this owner stops
/// a started stream, once, including when success arrives after a timeout.
@MainActor
final class PinStreamOwner {
    enum Status: Equatable {
        case idle, starting, stopRequested, running, stopping, stopped, startFailed, stopFailed
    }

    private(set) var status: Status = .idle
    private let expected: PinDisplaySignature
    private var shutdown: (@MainActor () async throws -> Void)?
    private let report: @MainActor (Status) -> Void
    private var stopTask: Task<Void, Never>?

    init(expected: PinDisplaySignature, report: @escaping @MainActor (Status) -> Void = { _ in }) {
        self.expected = expected
        self.report = report
    }

    func start(_ start: @MainActor () async throws -> Void,
               stop: @escaping @MainActor () async throws -> Void) async -> Bool {
        guard status == .idle else { return false }
        status = .starting
        shutdown = stop
        do {
            try await start()
        } catch {
            shutdown = nil
            status = .startFailed
            report(status)
            return false
        }
        let cancelled = status == .stopRequested
        status = .running
        if cancelled {
            requestStop()
            return false
        }
        return true
    }

    func accepts(_ current: PinDisplaySignature?) -> Bool {
        guard status == .running else { return false }
        guard current == expected else {
            requestStop()
            return false
        }
        return true
    }

    func requestStop() {
        switch status {
        case .idle: status = .stopped
        case .starting: status = .stopRequested
        case .running:
            guard let shutdown else { return }
            self.shutdown = nil
            status = .stopping
            stopTask = Task {
                do {
                    try await shutdown()
                    status = .stopped
                } catch {
                    status = .stopFailed
                }
                report(status)
                stopTask = nil
            }
        default: break
        }
    }

    func waitForStop() async { await stopTask?.value }
}
