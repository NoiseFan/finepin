import CoreImage
import Foundation
import Testing
@testable import FinepinCore

struct LivePinTests {
    let crop = CGRect(x: 21, y: 13, width: 96, height: 64)

    private func source() throws -> PinSource {
        try #require(PinSource(displayID: 42, displaySize: CGSize(width: 100, height: 70),
                               imageSize: CGSize(width: 200, height: 140), selection: crop))
    }

    @Test func readsOnlySelectedPixelsAndKeepsOriginalGridPhase() throws {
        let source = try source()
        #expect(source.sourceRect == CGRect(x: 10.5, y: 6.5, width: 48, height: 32))
        #expect(PinSource(displayID: 1, displaySize: crop.size, imageSize: crop.size, selection: crop) == nil)
        let image = MosaicReference.pattern(96, 64)
        let bounds = CGRect(origin: .zero, size: crop.size)
        for block in [4, 15, 16, 64] {
            var marks = ShapeMarkup()
            marks.commit(ShapeMark(mosaic: bounds, block: block), replacing: nil)
            let frame = try #require(PinFrame(sample: image, source: source, markup: marks, scale: 2))
            // Independent oracle in full display coordinates. Clamp *before*
            // translation so pixels beyond the selection can never contribute.
            let region = CGRect(x: 21, y: 63, width: 96, height: 64)
            let world = CIImage(cgImage: image).clampedToExtent()
                .transformed(by: CGAffineTransform(translationX: region.minX, y: region.minY))
                .applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: block,
                                                            kCIInputCenterKey: CIVector(x: 0, y: 140)])
            let reference = try #require(MosaicReference.context.createCGImage(world, from: region,
                                                                             format: .RGBA8, colorSpace: MosaicReference.space))
            let actual = MosaicReference.pixels(frame.preview)
            #expect(MosaicReference.differences(actual, MosaicReference.pixels(reference)) == 0)
            #expect(MosaicReference.differences(actual, MosaicReference.pixels(image)) > 5000)
        }
    }

    @Test func liveDefaultPersistsInIsolatedSuite() throws {
        let name = "dev.finepin.test.\(UUID())"
        let store = try #require(UserDefaults(suiteName: name))
        defer { store.removePersistentDomain(forName: name) }
        let prefs = PinPreferences(store)
        #expect(prefs.mode == .still)
        prefs.mode = .live
        let reopened = PinPreferences(try #require(UserDefaults(suiteName: name)))
        #expect(reopened.mode == .live)
        reopened.mode = .still
        #expect(prefs.mode == .still)
    }

    @Test func directLiveKeepsMaskChangesAndTheirRedoIndicesOnly() throws {
        let first = ShapeMark(mosaic: CGRect(x: -4, y: 0, width: 60, height: 39), block: 16)
        let second = ShapeMark(mosaic: CGRect(x: 34, y: 12, width: 44, height: 32), block: 4)
        let edited = first.offset(by: CGSize(width: 3, height: 4))
        var all = ShapeMarkup()
        all.commit(ShapeMark(rect: crop, style: ShapeStyle()), replacing: nil)
        all.commit(first, replacing: nil)
        all.commit(ShapeMark(rect: crop, style: ShapeStyle()), replacing: nil)
        all.commit(second, replacing: nil)
        all.commit(nil, replacing: 0)
        all.commit(edited, replacing: 0)
        all.commit(nil, replacing: 2)
        all.undo()
        var only = all.redactionsOnly()
        #expect(only.marks == [edited, second] && only.canRedo)
        only.redo()
        #expect(only.marks == [edited])
        only.undo()
        only.undo()
        #expect(only.marks == [first, second])
        only.undo()
        #expect(only.marks == [first])
        only.undo()
        #expect(only.marks.isEmpty && !only.canUndo)
        #expect(all.marks.count == 3)
    }

    @MainActor
    private final class Feed: PinVideoStream {
        var callback: ((CGImage?) -> Void)?
        var stops = 0
        func start(_ deliver: @escaping @MainActor (CGImage?) -> Void) { callback = deliver }
        func stop() { stops += 1 }
    }

    @MainActor
    @Test func timeoutInvalidFramesLateFirstFrameAndRepeatedStop() async throws {
        let feed = Feed()
        let session = LivePinSession(source: try source(), markup: ShapeMarkup(), scale: 2, stream: feed)
        var frames = 0
        var failures = 0
        session.onFrame = { _, _ in frames += 1 }
        session.onFailure = { _ in failures += 1 }
        session.start(deadline: .milliseconds(10))
        feed.callback?(MosaicReference.pattern(92, 64))
        #expect(frames == 0)
        // Other main-actor tests can delay the timer's first scheduling turn.
        for _ in 0..<200 where failures == 0 { try await Task.sleep(for: .milliseconds(5)) }
        try #require(failures == 1)
        feed.callback?(MosaicReference.pattern(96, 64))
        session.stop()
        #expect(feed.stops == 1 && failures == 1 && frames == 0)
    }

    @MainActor
    @Test func sequenceFailureAndFrozenLastGoodFrame() throws {
        let feed = Feed()
        let session = LivePinSession(source: try source(), markup: ShapeMarkup(), scale: 1, stream: feed)
        var frames: [PinFrame] = []
        var failures = 0
        session.onFrame = { _, frame in frames.append(frame) }
        session.onFailure = { _ in failures += 1 }
        session.start()
        let first = MosaicReference.pattern(96, 64)
        let second = MosaicReference.pattern(96, 64, transparent: true)
        feed.callback?(first)
        feed.callback?(second)
        feed.callback?(nil)
        feed.callback?(first)
        #expect(frames.count == 2)
        #expect(frames.last?.document.image === second)
        #expect(failures == 1 && feed.stops == 1)
    }
}

extension LivePinTests {
    @MainActor
    @Test func bothModesKeepMasksAndUnpinUsesThePresentedFrame() throws {
        let source = try source()
        let a = MosaicReference.pattern(96, 64)
        let b = MosaicReference.pattern(96, 64, transparent: true)
        let mask = ShapeMark(mosaic: CGRect(x: 0, y: 12, width: 80, height: 50), block: 16)
        let over = ShapeMark(mosaic: CGRect(x: 20, y: 14, width: 75, height: 50), block: 4)
        let hidden = ShapeMark(mosaic: CGRect(x: -80, y: -50, width: 36, height: 32), block: 8)
        let rectangle = ShapeMark(rect: CGRect(x: 20, y: 6, width: 50, height: 42), style: ShapeStyle())
        var markup = ShapeMarkup()
        for mark in [rectangle, mask, over, hidden] { markup.commit(mark, replacing: nil) }
        markup.undo()
        let safe = try #require(PinFrame(sample: a, source: source, markup: markup, scale: 2))
        let old = PinPlayback(frame: safe)
        let live = PinPlayback(frame: safe)
        let direct = Feed()
        let switched = Feed()
        let s1 = LivePinSession(source: source, markup: markup.redactionsOnly(), scale: 2, stream: direct)
        let s2 = LivePinSession(source: source, markup: markup, scale: 2, stream: switched)
        live.attach(s1)
        old.attach(s2)
        s1.start()
        s2.start()
        #expect(live.waiting && old.waiting)
        direct.callback?(a)
        switched.callback?(b)
        #expect(live.mode == .live && old.mode == .live)
        #expect(live.current.document.markup.marks == [mask, over])
        #expect(old.current.document.markup.marks == [rectangle, mask, over])
        #expect(live.current.document.canRedo && old.current.document.canRedo)
        for frame in [live.current, old.current] {
            let image = frame.document.image
            let actual = MosaicReference.pixels(frame.preview)
            let raw = MosaicReference.pixels(image)
            #expect(MosaicReference.differences(actual, raw) > 3400)
            for (rect, block) in [(CGRect(x: 0, y: 12, width: 20, height: 50), 16),
                                  (CGRect(x: 20, y: 14, width: 75, height: 50), 4)] {
                let world = CIImage(cgImage: image).clampedToExtent()
                    .transformed(by: CGAffineTransform(translationX: 21, y: 63))
                    .applyingFilter("CIPixellate", parameters: [kCIInputScaleKey: block,
                                                                kCIInputCenterKey: CIVector(x: 0, y: 140)])
                let region = CGRect(x: 21, y: 63, width: 96, height: 64)
                let expected = MosaicReference.pixels(try #require(MosaicReference.context.createCGImage(
                    world, from: region, format: .RGBA8, colorSpace: MosaicReference.space)))
                var errors = 0
                for i in actual.indices where rect.contains(CGPoint(x: i % 96, y: i / 96)) {
                    if actual[i] != expected[i] { errors += 1 }
                }
                #expect(errors == 0)
            }
        }
        live.beginEditing()
        direct.callback?(b)
        #expect(live.current.document.image === a)
        live.resume()
        #expect(live.current.document.image === b && direct.stops == 0)
        old.freeze()
        switched.callback?(a)
        #expect(old.mode == .still && old.current.document.image === b && switched.stops == 1)
        #expect(live.mode == .live)
        live.beginEditing()
        let frozen = live.current.document
        let editor = try EditorSource(sessionID: UUID(), image: frozen.image, markup: frozen.markup,
                                      scale: frozen.scale, mosaic: frozen.mosaic, surface: .pin)
        let accepted = try editor.handoff(sourceDismissed: true, destinationFocused: true)
        var document = try EditorDocument(source: editor, accepted: accepted)
        live.freeze()
        direct.callback?(a)
        document.redo()
        #expect(document.markup.marks == [mask, over, hidden])
        let restored = PinPlayback(frame: try #require(PinFrame(document)))
        #expect(restored.mode == .still && restored.current.document.image === b && direct.stops == 1)
        #expect(MosaicReference.differences(MosaicReference.pixels(restored.current.preview),
                                            MosaicReference.pixels(live.current.preview)) == 0)
    }

    @MainActor
    @Test func failedSwitchAndInvalidFrameKeepLastProtectedImage() throws {
        let source = try source()
        let image = MosaicReference.pattern(96, 64)
        var markup = ShapeMarkup()
        markup.commit(ShapeMark(mosaic: CGRect(origin: .zero, size: crop.size), block: 16), replacing: nil)
        let safe = try #require(PinFrame(sample: image, source: source, markup: markup, scale: 1))
        let pin = PinPlayback(frame: safe)
        var updates = 0
        var failures = 0
        pin.onDisplay = { _ in updates += 1 }
        pin.onFailure = { failures += 1 }
        for _ in 0..<2 {
            let feed = Feed()
            let session = LivePinSession(source: source, markup: markup, scale: 1, stream: feed)
            pin.attach(session)
            session.start()
            feed.callback?(nil)
            feed.callback?(image)
            #expect(pin.current.preview === safe.preview && feed.stops == 1 && !pin.waiting)
        }
        #expect(updates == 0 && failures == 2)
        let feed = Feed()
        let session = LivePinSession(source: source, markup: markup, scale: 1, stream: feed)
        pin.attach(session)
        session.start()
        feed.callback?(image)
        let accepted = pin.current.preview
        feed.callback?(MosaicReference.pattern(50, 50))
        #expect(updates == 1 && failures == 3 && pin.mode == .still && pin.current.preview === accepted)
        let broken = MosaicSource(image: image) { _,_ in nil }
        var invalid = EditorDocument(crop: image, mosaic: broken)
        invalid.markup = markup
        #expect(PinFrame(invalid) == nil)
    }
}
