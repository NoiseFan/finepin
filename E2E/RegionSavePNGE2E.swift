import AppKit
import ApplicationServices
import ImageIO
import UniformTypeIdentifiers

@MainActor
enum RegionSavePNGE2E {
    static func run(appURL: URL) throws {
        var saved: [String: Data] = [:]
        try RegionCaptureFixture.withCandidate(appURL: appURL, selectionOffset: CGPoint(x: 27, y: 19),
                                               guardedSavePanel: true, afterExit: { directory in
            try checkDirectory(directory, previous: saved, newName: nil)
        }) { fixture in
            for round in 1...2 {
                print("STEP_START name=select-and-save round=\(round)")
                let palette = try fixture.select(round: round)
                let name = "Region-\(round)-\(UUID().uuidString).png"
                let png = try saveAndVerify(fixture, name: name, palette: palette, previous: saved)
                saved[name] = png
                print("STEP_PASS name=select-and-save round=\(round) file=\(name) bytes=\(png.count)")
            }
        }
    }

    // Expected crop in points relative to the screen center, independent of the actual drag.
    static func saveAndVerify(_ fixture: RegionCaptureFixture, name: String,
                              palette: [RegionCopyFixture.RGB], previous: [String: Data],
                              expectedCrop: CGRect? = nil) throws -> Data {
        if fixture.guardedSavePanel { try fixture.verifyOutputDirectory() }
        let panel = try fixture.openSavePanel()
        return try savePNG(fixture, panel: panel, name: name, previous: previous) { png in
            if let expectedCrop {
                try verify(png, scale: fixture.scale, palette: palette, crop: expectedCrop)
            } else {
                try verify(png, scale: fixture.scale, palette: palette)
            }
        }
    }

    static func savePNG(_ fixture: RegionCaptureFixture, panel: AXUIElement, name: String,
                        previous: [String: Data], verifyImage: (Data) throws -> Void) throws -> Data {
        if fixture.guardedSavePanel { try fixture.verifyOutputDirectory() }
        try checkDirectory(fixture.directory, previous: previous, newName: nil)
        let press: AXError
        if fixture.guardedSavePanel {
            press = try RegionSaveDestination(fixture, panel).saveInPrivateDirectory(name: name, previous: previous)
        } else {
            let button = try RegionSaveDestination(fixture, panel).prepare(name: name, previous: previous)
            press = AXUIElementPerformAction(button, kAXPressAction as CFString)
        }
        try fixture.checkAccess(press, operation: "save-confirm")
        guard press == .success else {
            throw RunnerError.assertionFailed("save-confirm expected=AXPress actual=AXError(\(press.rawValue))")
        }
        try fixture.expectClosed()

        // Finepin completes its atomic write before closing the overlay.
        if fixture.guardedSavePanel { try fixture.verifyOutputDirectory() }
        try checkDirectory(fixture.directory, previous: previous, newName: name)
        let png = try readPNG(fixture.directory.appendingPathComponent(name))
        try verifyImage(png)
        guard fixture.process.isRunning else {
            throw RunnerError.assertionFailed("after-save file=\(name) expected=running actual=exited")
        }
        if fixture.guardedSavePanel { fixture.recordOutput(png, name: name) }
        return png
    }

    static func checkDirectory(_ directory: URL, previous: [String: Data], newName: String?) throws {
        let metadata = try FileManager.default.attributesOfItem(atPath: directory.path)
        guard metadata[.type] as? FileAttributeType == .typeDirectory else {
            throw RunnerError.assertionFailed("save-directory expected=private-directory actual=changed")
        }
        let entries = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        var expected = Set(previous.keys)
        if let newName { expected.insert(newName) }
        guard Set(entries) == expected else {
            throw RunnerError.assertionFailed("save-files expected=\(expected.count)-exact-names actual=\(entries.count)-mismatch")
        }
        try checkPreviousFiles(directory, previous: previous)
    }

    static func checkPreviousFiles(_ directory: URL, previous: [String: Data]) throws {
        for (name, data) in previous {
            guard try readPNG(directory.appendingPathComponent(name)) == data else {
                throw RunnerError.assertionFailed("save-files expected=previous-unchanged actual=modified")
            }
        }
    }

    private static func readPNG(_ url: URL) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)
        guard fd >= 0 else {
            throw RunnerError.assertionFailed("save-read expected=readable-file actual=errno(\(errno))")
        }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_size > 0,
              let bytes = try FileHandle(fileDescriptor: fd, closeOnDealloc: false).readToEnd(),
              bytes.count == info.st_size else {
            throw RunnerError.assertionFailed("save-read expected=nonempty-regular-file actual=invalid")
        }
        return bytes
    }

    static func verify(_ png: Data, scale: CGFloat, palette: [RegionCopyFixture.RGB]) throws {
        try verify(png, scale: scale, palette: palette, crop: CGRect(x: -85, y: -53, width: 224, height: 144))
    }

    static func decodePNG(_ png: Data) throws -> CGImage {
        // ImageIO can decode every pixel and still report complete when IEND is missing.
        let endChunk: [UInt8] = [0, 0, 0, 0, 73, 69, 78, 68, 174, 66, 96, 130]
        guard png.suffix(endChunk.count).elementsEqual(endChunk),
              let source = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              CGImageSourceGetCount(source) == 1, CGImageSourceGetStatus(source) == .statusComplete,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              CGImageSourceGetStatusAtIndex(source, 0) == .statusComplete else {
            throw RunnerError.assertionFailed("save-decode expected=complete-single-PNG actual=invalid")
        }
        return image
    }

    private static func verify(_ png: Data, scale: CGFloat, palette: [RegionCopyFixture.RGB], crop: CGRect) throws {
        let image = try decodePNG(png)
        let width = Int(crop.width * scale)
        let height = Int(crop.height * scale)
        guard image.width == width, image.height == height else {
            throw RunnerError.assertionFailed("save-size expected=\(width)x\(height) actual=\(image.width)x\(image.height)")
        }
        let format = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        guard palette.count == 4, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: width * 4, space: space, bitmapInfo: format),
              let data = context.data else {
            throw RunnerError.assertionFailed("save-pixels expected=sRGB-four-quadrants actual=invalid-fixture")
        }
        context.setBlendMode(.copy)
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        // The 13 x 9 pt marker begins 53 pt left and 29 pt above the grid intersection.
        let splitX = Int(-crop.minX * scale)
        let splitY = Int(-crop.minY * scale)
        let markerX = Int((-crop.minX - 53) * scale)..<Int((-crop.minX - 40) * scale)
        let markerY = Int((-crop.minY - 29) * scale)..<Int((-crop.minY - 20) * scale)
        for y in 0..<height {
            for x in 0..<width {
                let quadrant = (y < splitY ? 0 : 2) + (x < splitX ? 0 : 1)
                let color = palette[markerX.contains(x) && markerY.contains(y) ? 3 : quadrant]
                let pixel = pixels + 4 * (y * width + x)
                guard pixel[0] == color.red, pixel[1] == color.green, pixel[2] == color.blue, pixel[3] == 255 else {
                    let actual = "\(pixel[0]),\(pixel[1]),\(pixel[2]),\(pixel[3])"
                    throw RunnerError.assertionFailed("save-pixel x=\(x) y=\(y) expected=\(color),255 actual=\(actual)")
                }
            }
        }
        print("STEP_PASS name=save-pixels width=\(width) height=\(height) checked=\(width * height)")
    }
}

private extension RegionSaveDestination {
    func prepare(name: String, previous: [String: Data]) throws -> AXUIElement {
        let (field, filename) = try chooseDirectoryAndVerify(name: name)
        do {
            let saves = try visibleControls(in: panel).filter {
                try ax.role($0) == kAXButtonRole && ax.attribute($0, kAXTitleAttribute, optional: true) as? String == "Save"
            }
            guard saves.count == 1, let save = saves.first,
                  try owned(save, by: panel), try hittable(save) else { throw blocked("save-controls") }
            try RegionSavePNGE2E.checkDirectory(fixture.directory, previous: previous, newName: nil)
            try verifyDestination(field: field, filename: filename)
            print("STEP_PASS name=verified-save-destination file=\(name)")
            return save
        } catch {
            throw panelError(error)
        }
    }
}
