import CoreGraphics
import Foundation
import Testing
@testable import FinepinCore

@MainActor
struct ScrollWheelTests {
    private let front = ScrollWheelTarget(pid: 10, windowID: 21)
    private let back = ScrollWheelTarget(pid: 11, windowID: 35)
    private let center = CGPoint(x: -280, y: 155)

    private func makeWheel(resolve: @escaping (CGPoint) -> ScrollWheelTarget?,
                           post: @escaping (ScrollWheelTarget, CGPoint, ScrollWheelDelta) -> Bool,
                           read: @escaping (ScrollWheelTarget, CGPoint) async -> ScrollWheelPosition? = { _, _ in nil })
        throws -> ScrollWheel {
        let frame = CGRect(x: -400, y: -100, width: 400, height: 300)
        let signature = PinDisplaySignature(id: 7, frame: frame, scale: 2,
                                            pixels: CGSize(width: 800, height: 600), rotation: 0, mode: 5)
        let source = try #require(PinSource(displayID: 7, displaySize: frame.size, imageSize: signature.pixels,
                                            selection: CGRect(x: 120, y: 60, width: 240, height: 100),
                                            signature: signature))
        // Quartz selection [-340, -220) x [130, 180), top-left origin.
        return try #require(ScrollWheel(source: source, displayBounds: CGRect(x: -400, y: 100, width: 400, height: 300),
                                        resolve: resolve, post: post, read: read))
    }

    private func manual() throws -> ScrollWheelDelta {
        try #require(ScrollWheelDelta(continuous: true, pixels: -7, lines: -1, fixed: -0.7, phase: 2, momentum: 0))
    }

    @Test func automaticLocksCenterRejectsManualAndSendsDownOnly() throws {
        var posts: [ScrollWheelDelta] = []
        let wheel = try makeWheel(resolve: { point in
            #expect(point == center)
            return front
        }, post: { target, point, delta in
            #expect(target == front && point == center)
            posts.append(delta)
            return true
        })
        let input = try manual()
        #expect(!wheel.isAutomaticTargetCurrent())
        #expect(wheel.sendAutomatic(points: 1) == .ignored)
        #expect(wheel.lockAutomatic())
        #expect(!wheel.lockAutomatic())
        #expect(wheel.isAutomaticTargetCurrent() && posts.isEmpty)
        #expect(wheel.forwardManual(at: center, delta: input) == .ignored)
        for invalid in [0, -1, Int.max] {
            #expect(wheel.sendAutomatic(points: invalid) == .ignored)
        }
        #expect(wheel.sendAutomatic(points: 4) == .posted)
        let delta = try #require(posts.first)
        #expect(posts.count == 1 && delta.continuous && delta.pixels == -4)
        #expect(delta.phase == 0 && delta.momentum == 0)
        wheel.unlockAutomatic()
        #expect(wheel.sendAutomatic(points: 2) == .ignored)
        wheel.stop()
        #expect(!wheel.lockAutomatic())
        #expect(wheel.forwardManual(at: center, delta: input) == .ignored)
        #expect(posts.count == 1)
    }

    @Test func automaticCannotFallThroughToAnotherProcessOrSameProcessWindow() throws {
        let replacements: [ScrollWheelTarget?] = [nil, back, ScrollWheelTarget(pid: front.pid, windowID: 99)]
        for replacement in replacements {
            var current: ScrollWheelTarget? = front
            var posts: [ScrollWheelTarget] = []
            let wheel = try makeWheel(resolve: { _ in current }, post: { target, _, _ in
                posts.append(target)
                return true
            })
            #expect(wheel.lockAutomatic())
            #expect(wheel.sendAutomatic(points: 3) == .posted)
            current = replacement
            #expect(wheel.sendAutomatic(points: 3) == .targetLeft)
            current = front
            #expect(!wheel.isAutomaticTargetCurrent())
            #expect(wheel.sendAutomatic(points: 3) == .targetLeft)
            #expect(posts == [front])
            wheel.unlockAutomatic()
            current = back
            #expect(wheel.lockAutomatic())
            #expect(wheel.sendAutomatic(points: 3) == .posted)
            #expect(posts == [front, back])
        }
    }

    @Test func manualChecksQuartzBoundsAndForwardsVerticalUnitsAtPointer() async throws {
        var queries: [CGPoint] = []
        var posts: [ScrollWheelDelta] = []
        var reads: [CGPoint] = []
        let wheel = try makeWheel(resolve: { point in
            queries.append(point)
            return point.x < center.x ? front : back
        }, post: { target, point, delta in
            #expect(target == (point.x < center.x ? front : back))
            #expect(queries.last == point)
            posts.append(delta)
            return true
        }, read: { _, point in
            reads.append(point)
            return ScrollWheelPosition(value: 0.5, maximum: 1)
        })
        let touch = try manual()
        let mouse = try #require(ScrollWheelDelta(continuous: false, pixels: 10, lines: 1,
                                                  fixed: 1, phase: 0, momentum: 0))
        for point in [CGPoint(x: -341, y: 160), CGPoint(x: -220, y: 160),
                      CGPoint(x: -280, y: 129), CGPoint(x: -280, y: 180)] {
            #expect(wheel.forwardManual(at: point, delta: touch) == .ignored)
        }
        #expect(await wheel.position() == nil)
        #expect(queries.isEmpty && reads.isEmpty)
        let first = CGPoint(x: -340, y: 130)
        let second = CGPoint(x: -220.25, y: 179.75)
        #expect(wheel.forwardManual(at: first, delta: touch) == .posted)
        #expect(await wheel.position()?.value == 0.5)
        #expect(wheel.forwardManual(at: second, delta: mouse) == .posted)
        #expect(await wheel.position()?.maximum == 1)
        #expect(posts == [touch, mouse] && reads == [first, second])
    }

    @Test func zeroDeltaGestureEndOnlyClosesAnExistingGestureOnTheSameTarget() async throws {
        let touch = try manual()
        let end = try #require(ScrollWheelDelta(continuous: true, pixels: 0, lines: 0,
                                                fixed: 0, phase: 4, momentum: 0))
        var target = front
        var posts: [ScrollWheelDelta] = []
        var readPoint: CGPoint?
        let wheel = try makeWheel(resolve: { _ in target }, post: { target, _, delta in
            #expect(target == front)
            posts.append(delta)
            return true
        }, read: { _, point in
            readPoint = point
            return nil
        })
        #expect(wheel.forwardManual(at: center, delta: end) == .ignored)
        #expect(wheel.forwardManual(at: center, delta: touch) == .posted)
        #expect(wheel.forwardManual(at: CGPoint(x: -260, y: 150), delta: end) == .posted)
        #expect(wheel.forwardManual(at: center, delta: end) == .ignored)
        _ = await wheel.position()
        #expect(readPoint == center)
        #expect(wheel.forwardManual(at: center, delta: touch) == .posted)
        target = back
        #expect(wheel.forwardManual(at: center, delta: end) == .ignored)
        #expect(posts == [touch, end, touch])
    }

    @Test func horizontalOnlyInvalidAndFailedInputsCannotSeedAX() async throws {
        #expect(ScrollWheelDelta(continuous: true, pixels: 0, lines: 0, fixed: 0, phase: 2, momentum: 0) == nil)
        #expect(ScrollWheelDelta(continuous: true, pixels: 0, lines: 0, fixed: .nan, phase: 2, momentum: 0) == nil)
        #expect(ScrollWheelDelta(continuous: false, pixels: 0, lines: .max, fixed: 1, phase: 0, momentum: 0) == nil)
        var reads = 0
        let wheel = try makeWheel(resolve: { _ in front }, post: { _, _, _ in false }, read: { _, _ in
            reads += 1
            return nil
        })
        let input = try manual()
        #expect(wheel.forwardManual(at: center, delta: input) == .unavailable)
        #expect(await wheel.position() == nil)
        #expect(reads == 0)
    }

    @Test func targetQueryIsIndependentOfMissingAXAndLatchesLossDuringMatch() async throws {
        var current = front
        let wheel = try makeWheel(resolve: { _ in current }, post: { _, _, _ in
            Issue.record("A target check must never post")
            return true
        })
        #expect(wheel.lockAutomatic())
        #expect(await wheel.position() == nil)
        #expect(wheel.isAutomaticTargetCurrent())
        current = back
        #expect(!wheel.isAutomaticTargetCurrent())
        current = front
        #expect(!wheel.isAutomaticTargetCurrent())
        #expect(wheel.sendAutomatic(points: 1) == .targetLeft)
    }

    @Test func lateAXResultRejectedAfterReplacementRelockOrStop() async throws {
        for change in 0...2 {
            var target = front
            var changeFocus: (() -> Void)?
            let wheel = try makeWheel(resolve: { _ in target }, post: { _, _, _ in true }, read: { _, _ in
                changeFocus?()
                return ScrollWheelPosition(value: 1, maximum: 1)
            })
            #expect(wheel.lockAutomatic())
            changeFocus = { [weak wheel] in
                switch change {
                case 0: target = back
                case 1:
                    wheel?.unlockAutomatic()
                    #expect(wheel?.lockAutomatic() == true)
                default: wheel?.stop()
                }
            }
            #expect(await wheel.position() == nil)
            #expect(wheel.isAutomaticTargetCurrent() == (change == 1))
        }
    }

    @Test func malformedOrBlockingSurfacesDoNotExposeAnUnderlyingWindow() {
        func window(_ target: ScrollWheelTarget, layer: Int = 0, alpha: CGFloat = 1) -> [String: Any] {
            [kCGWindowNumber as String: target.windowID, kCGWindowOwnerPID as String: target.pid,
             kCGWindowBounds as String: CGRect(x: -400, y: 100, width: 400, height: 300).dictionaryRepresentation,
             kCGWindowLayer as String: layer, kCGWindowAlpha as String: NSNumber(value: Double(alpha))]
        }
        func hit(_ surface: [String: Any]) -> ScrollWheelTarget? {
            ScrollWheelTarget.front(at: center, windows: [window(.init(pid: 1, windowID: 2)), surface, window(back)],
                                    excluding: 1, trackingSurface: { _, layer, _ in layer == 20 })
        }
        #expect(hit(window(front)) == front)
        #expect(hit(window(front, alpha: 0)) == back)
        #expect(hit(window(front, layer: 20)) == back)
        #expect(hit(window(front, layer: 3)) == nil)
        var unknown = window(front)
        unknown.removeValue(forKey: kCGWindowOwnerPID as String)
        #expect(hit(unknown) == nil)
        #expect(hit([:]) == nil)
    }

    @Test func failedBarQueryCannotSelectAnOuterDocumentInstead() {
        enum Failure: Error { case timedOut }
        var visited: [Int] = []
        let position = try? ScrollWheelPosition.read(from: 0, parent: { $0 + 1 }, bar: { node in
            visited.append(node)
            if node == 0 { return nil }
            if node == 1 { throw Failure.timedOut }
            return node
        }, value: { _ in 1 }, maximum: { _ in 1 })
        #expect(position == nil && visited == [0, 1])
    }

    @Test func nearestVerticalBarOnlyAndNoInventedMaximum() {
        func read(_ current: Double?, _ limit: Double?) -> ScrollWheelPosition? {
            ScrollWheelPosition.read(from: 0, parent: { $0 + 1 }, bar: { $0 == 0 ? nil : $0 },
                                     value: { $0 == 1 ? current : 100 }, maximum: { $0 == 1 ? limit : 100 })
        }
        #expect(read(0.75, 1) == ScrollWheelPosition(value: 0.75, maximum: 1))
        #expect(read(0.75, nil) == ScrollWheelPosition(value: 0.75, maximum: nil))
        #expect(read(0, 0)?.maximum == nil)
        #expect(read(0.5, .infinity)?.maximum == nil)
        #expect(read(nil, 1) == nil && read(.nan, 1) == nil)
        var visits = 0
        let missing = ScrollWheelPosition.read(from: 0, parent: { $0 }, bar: { _ in
            visits += 1
            return nil
        }, value: { _ in 1 }, maximum: { _ in 1 })
        #expect(missing == nil && visits == 64)
    }
}
