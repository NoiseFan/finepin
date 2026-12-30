import CoreGraphics
import Foundation
import Testing
@testable import FinepinCore

/// Independent, generated RGBA row IDs. No screen, window or pasteboard input.
@Suite(.serialized)
struct ScrollStitchTests {
    private let stitcher = ScrollStitcher()

    private func page(width: Int = 79, height: Int = 144, offset: Int = 0,
                      header: Int = 0, footer: Int = 0,
                      paint: (Int, UnsafeMutableBufferPointer<UInt32>) -> Void = { _, _ in }) -> CGImage {
        let context = bitmap(width, height)
        let bytes = context.data!.assumingMemoryBound(to: UInt32.self)
        for y in 0..<height {
            let row = UnsafeMutableBufferPointer(start: bytes + y * width, count: width)
            if y < header {
                row.initialize(repeating: 0xFF00AA00 + UInt32(y))
            } else if y >= height - footer {
                row.initialize(repeating: 0xFF00BB00 + UInt32(height - y))
            } else {
                row.initialize(repeating: 0xFFAA0000 + UInt32(offset + y - header))
            }
            paint(y, row)
        }
        return context.makeImage()!
    }

    private func bitmap(_ width: Int, _ height: Int) -> CGContext {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    }

    private func pixels(_ image: CGImage) -> [UInt32] {
        let context = bitmap(image.width, image.height)
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        return Array(UnsafeBufferPointer(start: context.data!.assumingMemoryBound(to: UInt32.self),
                                         count: image.width * image.height))
    }

    private func check(_ snapshot: ScrollStitchSnapshot, equals expected: CGImage) async throws {
        let image = try #require(await snapshot.makeImage())
        try #require(image.width == expected.width && image.height == expected.height)
        let matches = pixels(image) == pixels(expected)
        #expect(matches)
    }

    private func accept(_ image: CGImage, after previous: ScrollStitchSnapshot? = nil) async throws -> ScrollStitchSnapshot {
        let result = await stitcher.match(image, against: previous)
        guard case .accepted(let snapshot) = result else {
            throw TestFailure.expectedAppend
        }
        return snapshot
    }

    private enum TestFailure: Error { case expectedAppend }

    private func reject(_ image: CGImage, after previous: ScrollStitchSnapshot? = nil) async {
        guard case .rejected = await stitcher.match(image, against: previous) else {
            Issue.record("Expected a rejected frame")
            return
        }
    }

    @Test func fixedBarsAndMovingBodyAreContinuousAtEverySeam() async throws {
        for (top, bottom) in [(0, 0), (17, 0), (0, 23), (17, 23)] {
            let first = try await accept(page(header: top, footer: bottom))
            var snapshot = first
            for offset in [1, 14, 49, 91, 93] {
                snapshot = try await accept(page(offset: offset, header: top, footer: bottom), after: snapshot)
                try await check(snapshot, equals: page(height: 144 + offset, header: top, footer: bottom))
            }
            try await check(first, equals: page(header: top, footer: bottom))
        }
    }

    @Test func unchangedAndRecoveryAfterReverseJumpChangeAndResize() async throws {
        let first = try await accept(page())
        let good = try await accept(page(offset: 42), after: first)
        for offset in [0, 41, 120, 188, 9_000] {
            await reject(page(offset: offset), after: good)
        }
        await reject(page(width: 78, offset: 50), after: good)
        await reject(page(height: 143, offset: 50), after: good)
        await reject(page(offset: 61) { y, row in
            if y == 64 { row.initialize(repeating: 0xFF8800AA) }
        }, after: good)
        guard case .unchanged = await stitcher.match(page(offset: 42), against: good) else {
            Issue.record("Returning to the last reference should resume without an append")
            return
        }
        try await check(good, equals: page(height: 186))
        let resumed = try await accept(page(offset: 57), after: good)
        try await check(resumed, equals: page(height: 201))
    }

    @Test func uniformScenesAndRepeatedOverlapNeverGuessAnOffset() async throws {
        let blank = page { _, row in row.initialize(repeating: .max) }
        let first = try await accept(blank)
        guard case .unchanged = await stitcher.match(blank, against: first) else {
            Issue.record("Stationary white must not count as a failure")
            return
        }
        await reject(page { _, row in row.initialize(repeating: 0xFF112233) }, after: first)
        // Neither unique tail lies in the overlap. A repeating match is still ambiguous.
        let reference = page { y, row in
            if y >= 36 { row.initialize(repeating: 0xFF112200 + UInt32(y % 15)) }
        }
        let repeating = page(offset: 36) { y, row in
            if y < 108 { row.initialize(repeating: 0xFF112200 + UInt32((y + 36) % 15)) }
        }
        let previous = try await accept(reference)
        await reject(repeating, after: previous)
        try await check(previous, equals: reference)
    }

    @Test func candidatesCanBeDiscardedWithoutMutatingAnOutputInFlight() async throws {
        let first = try await accept(page())
        let accepted = try await accept(page(offset: 31), after: first)
        async let output = accepted.makeImage()
        let late = try await accept(page(offset: 87), after: accepted)
        let chosen = try await accept(page(offset: 35), after: accepted)
        let original = try #require(await output)
        let matches = pixels(original) == pixels(page(height: 175))
        #expect(matches)
        try await check(late, equals: page(height: 231))
        try await check(chosen, equals: page(height: 179))
    }

    @Test func minimumAndInvalidGeometry() async throws {
        await reject(page(width: 31))
        await reject(page(height: 31))
        let first = try await accept(page(width: 32, height: 32))
        let next = try await accept(page(width: 32, height: 32, offset: 11), after: first)
        try await check(next, equals: page(width: 32, height: 43))
        let large = page(width: 32, height: 24_001)
        guard case .imageLimit = await stitcher.match(large, against: nil) else {
            Issue.record("Oversized seed should not initialize the canvas")
            return
        }
    }

    private func document(offset: Int, height: Int = 360, scrollbar: Bool = false,
                          hover: Bool = false, animate: Bool = false) -> CGImage {
        page(width: 403, height: height, offset: offset, header: 21, footer: 24) { y, row in
            if y < 21 || y >= height - 24 {
                if y == height - 1 { row[20] = 0xFF121200 + UInt32(offset) }
                if y == 0 { row[20] = 0xFF343400 + UInt32(offset) }
                return
            }
            let line = y - 21 + offset
            row.initialize(repeating: .max)
            // Short, left-aligned numbered lines with lots of white leading.
            if line % 30 >= 18 {
                for x in 24..<104 where (x + line) % 5 != 0 {
                    row[x] = 0xFF040000 + UInt32(line / 30)
                }
            }
            if scrollbar && (60..<150).contains(y - offset / 3) {
                for x in 391..<403 { row[x] = 0xFF999999 }
            }
            if hover && y == 136 { row[71] = 0xFF445566 }
            if animate && (132..<176).contains(y) { row[71] = 0xFF996633 }
        }
    }

    @Test func sparseDocumentSurvivesScrollbarHoverAndChangingBarBadges() async throws {
        let first = try await accept(document(offset: 0))
        let second = try await accept(document(offset: 85, scrollbar: true, hover: true), after: first)
        let final = try await accept(document(offset: 112), after: second)
        #expect(final.height == 472)
        let image = try #require(await final.makeImage())
        let actual = pixels(image)
        var expected = pixels(document(offset: 0, height: 472))
        expected[471 * 403 + 20] = 0xFF121200 + 112
        let equal = actual == expected
        #expect(equal)
        await reject(document(offset: 135, animate: true), after: final)
        await reject(document(offset: 101, scrollbar: true), after: final)
    }

    @Test func anAcceptedFrameOnlyAddsNewBodyRowsAndReplacesTheFooter() async throws {
        let first = try await accept(page(footer: 12))
        let next = try await accept(page(offset: 36, footer: 12) { y, row in
            if y == 86 { row[40] = 0xFF0088AA }
            if y == 143 { row[40] = 0xFF7700CC }
        }, after: first)
        let expected = page(height: 180, footer: 12) { y, row in
            if y == 179 { row[40] = 0xFF7700CC }
        }
        try await check(next, equals: expected)
    }

    @Test func noiseCannotCreateAUniqueAlignmentFromRepetition() async throws {
        func repeated(_ position: Int) -> CGImage {
            page(width: 401, offset: position, header: 16, footer: 12) { y, row in
                guard (16..<132).contains(y) else { return }
                row.initialize(repeating: 0xFF112200 + UInt32((y + position) % 16))
                if position > 0 && y == 56 { row[80] = 0xFF778899 }
                if (40..<(76 + position)).contains(y) { row[396] = 0xFF884455 }
            }
        }
        let previous = try await accept(repeated(0))
        await reject(repeated(23), after: previous)
        try await check(previous, equals: repeated(0))
    }

    private func exerciseLimit(width: Int, frameHeight: Int, step: Int, limit: Int) async throws {
        func frame(_ y: Int) -> CGImage {
            page(width: width, height: frameHeight, offset: y)
        }
        var snapshot = try await accept(frame(0))
        let last = limit - frameHeight
        var y = 0
        while y < last - 1 {
            y = min(last - 1, y + step)
            snapshot = try await accept(frame(y), after: snapshot)
        }
        #expect(!snapshot.atLimit)
        #expect(snapshot.height == limit - 1)
        guard case .imageLimit = await stitcher.match(frame(last + 1), against: snapshot) else {
            Issue.record("An overrun must not append a partial strip")
            return
        }
        let before = try #require(await snapshot.makeImage(maxPixelSize: 1_000))
        let beforeLastRow = (1_999 * (limit - 1)) / 2_000
        #expect(pixels(before).last == 0xFFAA0000 + UInt32(beforeLastRow))
        let full = try await accept(frame(last), after: snapshot)
        #expect(full.height == limit)
        #expect(full.atLimit)
        let preview = try #require(await full.makeImage(maxPixelSize: 1_000))
        #expect(preview.height == 1_000)
        #expect(preview.width == (width * 1_000 + limit / 2) / limit)
        let samples = pixels(preview)
        let allRows = (0..<1_000).allSatisfy {
            let source = (2 * $0 + 1) * limit / 2_000
            return samples[$0 * preview.width] == 0xFFAA0000 + UInt32(source)
        }
        #expect(allRows)
        if width < 100 {
            try await check(snapshot, equals: page(width: width, height: limit - 1))
            try await check(full, equals: page(width: width, height: limit))
        }
    }

    @Test func thousandsOfSmallStepsReachHeightLimit() async throws {
        try await exerciseLimit(width: 47, frameHeight: 64, step: 8, limit: 24_000)
    }

    @Test func areaLimitIsIndependentOfHeightLimit() async throws {
        #expect(ScrollStitchSnapshot.maximumHeight(forWidth: 2_001) == 19_990)
        try await exerciseLimit(width: 2_000, frameHeight: 400, step: 200, limit: 20_000)
    }

    @Test func onlyScrollbarAndHoverAtTheReferenceAreUnchanged() async throws {
        let first = try await accept(document(offset: 0))
        let observed = document(offset: 0, scrollbar: true, hover: true)
        guard case .unchanged = await stitcher.match(observed, against: first) else {
            Issue.record("Transient scroll indicators must not count as motion")
            return
        }
        try await check(first, equals: document(offset: 0))
    }

    @Test func blankLineMarginsCanGrowAndShrinkOnSinglePixelSteps() async throws {
        var snapshot = try await accept(document(offset: 0))
        for offset in 1...65 {
            snapshot = try await accept(document(offset: offset), after: snapshot)
        }
        let full = try #require(await snapshot.makeImage())
        let expected = document(offset: 0, height: 425)
        var target = pixels(expected)
        target[424 * 403 + 20] = 0xFF121200 + 65
        let equal = pixels(full) == target
        #expect(equal)
    }

    @Test func isolatedMotionInOneBandCannotConfirmAWholePage() async throws {
        func partial(_ offset: Int) -> CGImage {
            page(offset: offset) { y, row in
                let line = y + offset
                if (25..<144).contains(line) { row.initialize(repeating: .max) }
            }
        }
        let first = try await accept(partial(0))
        await reject(partial(16), after: first)
    }

    @Test func singleForwardMatchStillLosesToAReverseAlternative() async throws {
        // A 90-row period in 144 rows gives exactly one plausible forward
        // shift (+54) and one reverse shift (-36). Neither is safe to append.
        func periodic(_ offset: Int) -> CGImage {
            page { y, row in
                row.initialize(repeating: 0xFFEE0000 + UInt32((y + offset) % 90))
            }
        }
        let first = try await accept(periodic(36))
        await reject(periodic(0), after: first)
        try await check(first, equals: periodic(36))
    }

    private func checkReverse(_ previous: CGImage, _ incoming: CGImage) async throws {
        let snapshot = try await accept(previous)
        let result = await stitcher.match(incoming, against: snapshot)
        switch result {
        case .rejected: break
        case .accepted(let candidate):
            Issue.record("An upward scroll was appended as +\(candidate.height - snapshot.height) rows")
        default: Issue.record("An upward scroll should be rejected")
        }
        try await check(snapshot, equals: previous)
        guard case .unchanged = await stitcher.match(previous, against: snapshot) else {
            Issue.record("The accepted reference must survive a reverse candidate")
            return
        }
    }

    @Test(arguments: [100, 120])
    func reverseOverlapJustUnderOneThirdVetoesPeriodicAppend(period: Int) async throws {
        func periodic(_ offset: Int) -> CGImage {
            page { y, row in
                row.initialize(repeating: 0xFFEE0000 + UInt32((y + offset) % period))
            }
        }
        // -97 has 47 matching rows, with a misleading +3 or +23 alternative.
        try await checkReverse(periodic(97), periodic(0))
    }

    @Test func stationaryTailCannotHideAnUpwardScroll() async throws {
        func image(_ values: [Int]) -> CGImage {
            page { y, row in row.initialize(repeating: 0xFFEE0000 + UInt32(values[y])) }
        }
        let tail = Array(0...53) + Array(0...17)
        let previous = Array(54...71) + Array(0...53) + tail
        let incoming = Array(0...71) + tail
        // The full -54 overlap has 90 rows. Trimming 72 equal rows from the
        // bottom before looking for the reverse leaves a misleading +18.
        try await checkReverse(image(previous), image(incoming))
    }

    @Test(arguments: [0, 12])
    func repeatedContentCanTouchARealFixedBar(footer: Int) async throws {
        // Up 71 in the moving page. Only one row of reverse overlap survives
        // if all 72 equal rows are treated as a footer. Down 18 is a decoy.
        func image(_ prefix: [Int], mirrored: Bool = false) -> CGImage {
            page(header: mirrored ? footer : 0, footer: mirrored ? 0 : footer) { y, row in
                let index = mirrored ? 143 - y : y
                if index >= 144 - footer { return }
                let value = index < 72 ? prefix[index] : (index - 72) % 71 + 1
                row.initialize(repeating: 0xFFEE0000 + UInt32(value))
            }
        }
        let previous = Array(0...71)
        let incoming = Array(18...71) + Array(100...116) + [0]
        try await checkReverse(image(previous), image(incoming))
        try await checkReverse(image(incoming, mirrored: true), image(previous, mirrored: true))
    }

    @Test func twoFixedBarsSupportSmallAutomaticSteps() async throws {
        var snapshot = try await accept(page(header: 24, footer: 24))
        for offset in [28, 56, 84] {
            snapshot = try await accept(page(offset: offset, header: 24, footer: 24), after: snapshot)
            try await check(snapshot, equals: page(height: 144 + offset, header: 24, footer: 24))
        }
    }

    @Test(arguments: [96, 118])
    func twoMatchingFooterRowsCannotVetoUniqueBodyMotion(reverseShift: Int) async throws {
        // Both variants have 75 unique overlapping body rows. Two equal
        // colors at a possible reverse seam are insufficient evidence.
        func image(height: Int = 144, offset: Int = 0) -> CGImage {
            page(height: height, offset: offset, header: 24, footer: 24) { y, row in
                let footer = height - 24
                if reverseShift == 96 && (footer..<(footer + 2)).contains(y) {
                    row.initialize(repeating: 0xFFAA0000 + UInt32(y - footer))
                }
                if reverseShift == 118 && offset == 0 && (24...25).contains(y) {
                    row.initialize(repeating: 0xFF00BB02 - UInt32(y - 24))
                }
            }
        }
        let original = try await accept(image())
        let advanced = try await accept(image(offset: 21), after: original)
        try await check(advanced, equals: image(height: 165))
        try await check(original, equals: image())
    }

    @Test func eightRowsWithOnlyOneMovingPairAreWeakEvidence() async throws {
        func image(height: Int = 144, offset: Int = 0) -> CGImage {
            page(height: height, offset: offset, header: 24, footer: 24) { y, row in
                let footer = height - 24
                let line = y >= footer ? y - footer : y - 24 + offset
                guard y >= 24, (0..<8).contains(line) else { return }
                // The second band is solid. Matching all eight rows
                // still cannot confirm a reverse shift.
                row.initialize(repeating: 0xFFAA0000 + UInt32(min(line, 2)))
            }
        }
        let first = try await accept(image())
        let next = try await accept(image(offset: 21), after: first)
        try await check(next, equals: image(height: 165))
    }

    @Test func eightDistinctRowsStillExposeReverseAmbiguity() async throws {
        func image(_ offset: Int) -> CGImage {
            page { y, row in row.initialize(repeating: 0xFFAA0000 + UInt32((y + offset) % 143)) }
        }
        // Seven rows down would look plausible, but eight distinct rows
        // also agree with an upward step of 136.
        try await checkReverse(image(136), image(0))
    }
}
