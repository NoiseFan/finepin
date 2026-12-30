import CoreGraphics
import Foundation
import Testing
@testable import FinepinCore

@MainActor
struct PinStreamOwnerTests {
    private let signature = PinDisplaySignature(id: 7, frame: CGRect(x: 0, y: 0, width: 160, height: 90),
                                                 scale: 2, pixels: CGSize(width: 320, height: 180),
                                                 rotation: 0, mode: 1)
    enum Fault: Error { case stop }

    /// Holds the producer in startup while the consumer cancels or times out.
    @MainActor
    final class Delayed: PinVideoStream {
        let owner: PinStreamOwner
        var resume: CheckedContinuation<Void, Never>?
        var starts = 0
        var stops = 0
        var task: Task<Void, Never>?

        init(_ expected: PinDisplaySignature) { owner = PinStreamOwner(expected: expected) }
        func start(_ deliver: @escaping @MainActor (CGImage?) -> Void) {
            task = Task {
                let running = await owner.start({
                    starts += 1
                    await withCheckedContinuation { resume = $0 }
                }, stop: { self.stops += 1 })
                if running { deliver(MosaicReference.pattern(32, 24)) }
            }
        }

        func stop() { owner.requestStop() }
    }

    @Test func cancelAndTimeoutBeforeLateSuccessfulStartStopExactlyOnce() async throws {
        for timeout in [false, true] {
            let stream = Delayed(signature)
            let source = try #require(PinSource(displayID: 7, displaySize: signature.frame.size,
                                                imageSize: signature.pixels,
                                                selection: CGRect(x: 29, y: 31, width: 32, height: 24),
                                                signature: signature))
            let session = LivePinSession(source: source, markup: ShapeMarkup(), scale: 2, stream: stream)
            var frames = 0
            var failures = 0
            session.onFrame = { _, _ in frames += 1 }
            session.onFailure = { _ in failures += 1 }
            session.start(deadline: timeout ? .milliseconds(20) : .seconds(3))
            for _ in 0..<200 where stream.resume == nil { await Task.yield() }
            let resume = try #require(stream.resume)
            if timeout {
                for _ in 0..<100 where failures == 0 { try await Task.sleep(for: .milliseconds(5)) }
            }
            session.stop()
            stream.stop()
            #expect(stream.stops == 0 && stream.owner.status == .stopRequested)
            resume.resume()
            await stream.task?.value
            await stream.owner.waitForStop()
            stream.stop()
            #expect(stream.starts == 1 && stream.stops == 1 && frames == 0)
            #expect(stream.owner.status == .stopped && failures == (timeout ? 1 : 0))
        }
    }

    @Test func failedStopHasAContentFreeTerminalStatus() async {
        var reports: [PinStreamOwner.Status] = []
        let owner = PinStreamOwner(expected: signature) { reports.append($0) }
        let ready = await owner.start({}, stop: { throw Fault.stop })
        #expect(ready)
        owner.requestStop()
        owner.requestStop()
        await owner.waitForStop()
        #expect(reports == [.stopFailed] && owner.status == .stopFailed)
        #expect(!owner.accepts(signature))
    }

    @Test func beforeEveryFrameIdentityGeometryPermissionAndModeMustMatch() async {
        func changed(_ id: CGDirectDisplayID = 7, frame: CGRect? = nil, pixels: CGSize? = nil,
                     scale: CGFloat = 2, rotation: Double = 0, mode: Int32 = 1) -> PinDisplaySignature {
            PinDisplaySignature(id: id, frame: frame ?? signature.frame, scale: scale,
                                pixels: pixels ?? signature.pixels, rotation: rotation, mode: mode)
        }
        let invalid: [PinDisplaySignature?] = [nil, changed(8), changed(frame: signature.frame.offsetBy(dx: 1, dy: 0)),
            changed(frame: CGRect(x: 0, y: 0, width: 160, height: 80)), changed(scale: 1),
            changed(rotation: 90), changed(mode: 2), changed(pixels: signature.frame.size)]
        for value in invalid {
            var stopped = 0
            let owner = PinStreamOwner(expected: signature)
            let started = await owner.start({}, stop: { stopped += 1 })
            #expect(started && owner.accepts(signature))
            #expect(!owner.accepts(value))
            #expect(!owner.accepts(signature))
            owner.requestStop()
            await owner.waitForStop()
            #expect(stopped == 1 && owner.status == .stopped)
        }
    }
}
