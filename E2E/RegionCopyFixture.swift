import AppKit
import ImageIO
import UniformTypeIdentifiers

@MainActor
final class RegionCopyFixture {
    struct RGB {
        let red: UInt8
        let green: UInt8
        let blue: UInt8

        var color: NSColor {
            NSColor(srgbRed: CGFloat(red) / 255, green: CGFloat(green) / 255,
                    blue: CGFloat(blue) / 255, alpha: 1)
        }
    }

    let window: NSWindow
    let receiver = RegionPasteReceiver()
    private let scale: CGFloat
    private let screenHeight: CGFloat
    private let selection = CGRect(x: 90, y: 70, width: 224, height: 144)

    init(screen: NSScreen) {
        scale = screen.backingScaleFactor
        screenHeight = screen.frame.maxY
        let visible = screen.visibleFrame
        let frame = CGRect(x: floor(visible.midX - 220), y: floor(visible.midY - 148), width: 440, height: 296)
        window = NSWindow(contentRect: frame, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.title = "Finepin E2E: Fixture and Paste Receiver"
        window.isReleasedWhenClosed = false
        window.contentView = receiver
        window.makeFirstResponder(receiver)

        let mainMenu = NSMenu()
        let edit = NSMenuItem()
        let submenu = NSMenu(title: "Edit")
        submenu.addItem(withTitle: "Paste", action: #selector(RegionPasteReceiver.paste(_:)), keyEquivalent: "v")
        edit.submenu = submenu
        mainMenu.addItem(edit)
        NSApplication.shared.mainMenu = mainMenu
    }

    var selectionOnDesktop: CGRect {
        let inScreen = window.convertToScreen(receiver.convert(selection, to: nil))
        return CGRect(x: inScreen.minX, y: screenHeight - inScreen.maxY, width: inScreen.width, height: inScreen.height)
    }

    func prepare(round: Int) -> [RGB] {
        let palette = [RGB(red: 220, green: 38, blue: 38), RGB(red: 23, green: 182, blue: 77),
                       RGB(red: 23, green: 85, blue: 212), RGB(red: 238, green: 191, blue: 27)]
        let ordered = round == 1 ? palette : Array(palette.reversed())
        receiver.prepare(palette: ordered, origin: CGPoint(x: selection.midX, y: selection.midY))
        window.display()
        return ordered
    }

    func verify(_ png: Data, expected: [RGB], round: Int) throws {
        guard let source = CGImageSourceCreateWithData(png as CFData, nil),
              CGImageSourceGetType(source) as String? == UTType.png.identifier,
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            throw RunnerError.assertionFailed("round \(round): Paste receiver data was not a decodable PNG")
        }
        let width = Int(selection.width * scale)
        let height = Int(selection.height * scale)
        guard image.width == width, image.height == height else {
            throw RunnerError.assertionFailed("round \(round): PNG was \(image.width)×\(image.height), expected \(width)×\(height)")
        }
        let pixels = NSBitmapImageRep(cgImage: image)
        for y in 0..<height {
            for x in 0..<width {
                let quadrant = (y < height / 2 ? 0 : 2) + (x < width / 2 ? 0 : 1)
                let color = expected[quadrant]
                guard let value = pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB),
                      abs(value.redComponent * 255 - CGFloat(color.red)) <= 12,
                      abs(value.greenComponent * 255 - CGFloat(color.green)) <= 12,
                      abs(value.blueComponent * 255 - CGFloat(color.blue)) <= 12,
                      value.alphaComponent >= 0.99 else {
                    let actual = pixels.colorAt(x: x, y: y)?.usingColorSpace(.sRGB)
                    throw RunnerError.assertionFailed(
                        "round \(round): incorrect PNG pixel at (\(x), \(y)); expected \(color), actual \(String(describing: actual))"
                    )
                }
            }
        }
        print("PNG_VERIFIED round=\(round) width=\(width) height=\(height) opaquePixels=\(width * height)")
    }
}

@MainActor
final class RegionPasteReceiver: NSView {
    private(set) var pastedPNG: Data?
    private var palette: [RegionCopyFixture.RGB] = []
    private var origin = CGPoint.zero

    override var acceptsFirstResponder: Bool { true }
    override var isFlipped: Bool { true }

    func prepare(palette: [RegionCopyFixture.RGB], origin: CGPoint) {
        pastedPNG = nil
        self.palette = palette
        self.origin = origin
        needsDisplay = true
    }

    @objc func paste(_ sender: Any?) {
        pastedPNG = NSPasteboard.general.data(forType: .png)
    }

    override func draw(_ dirtyRect: NSRect) {
        guard palette.count == 4 else { return }
        let quadrants = [
            CGRect(x: 0, y: 0, width: origin.x, height: origin.y),
            CGRect(x: origin.x, y: 0, width: bounds.width - origin.x, height: origin.y),
            CGRect(x: 0, y: origin.y, width: origin.x, height: bounds.height - origin.y),
            CGRect(x: origin.x, y: origin.y, width: bounds.width - origin.x, height: bounds.height - origin.y)
        ]
        for (color, frame) in zip(palette, quadrants) {
            color.color.setFill()
            frame.fill()
        }
    }
}

@MainActor
final class ClipboardFixture {
    private let pasteboard = NSPasteboard.general
    private let original: [[NSPasteboard.PasteboardType: Data]]
    private var ownedChangeCount: Int?
    private(set) var cleanChangeCount: Int
    var changeCount: Int { pasteboard.changeCount }

    init() {
        original = (pasteboard.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
        }
        cleanChangeCount = pasteboard.changeCount
    }

    init(requiringEmpty: Bool) throws {
        if requiringEmpty {
            let count = pasteboard.changeCount
            guard pasteboard.pasteboardItems?.isEmpty == true, pasteboard.changeCount == count else {
                throw RunnerError.desktopBlocked("clipboard expected=empty-before-fixture-init actual=occupied-or-changing")
            }
            original = []
            cleanChangeCount = count
            return
        }
        original = (pasteboard.pasteboardItems ?? []).map { item in
            Dictionary(uniqueKeysWithValues: item.types.compactMap { type in item.data(forType: type).map { (type, $0) } })
        }
        cleanChangeCount = pasteboard.changeCount
    }

    func assertEmptyUnchanged() throws {
        guard pasteboard.pasteboardItems?.isEmpty == true, changeCount == cleanChangeCount else {
            throw RunnerError.desktopBlocked("clipboard expected=empty-unchanged-generation actual=changed-or-occupied")
        }
    }

    func recordEmptyGeneration() throws {
        guard pasteboard.pasteboardItems?.isEmpty == true else {
            throw RunnerError.assertionFailed("clipboard expected=empty-after-restore actual=occupied")
        }
        cleanChangeCount = changeCount
    }

    func seed() throws -> Int {
        if let ownedChangeCount, ownedChangeCount != changeCount {
            throw RunnerError.assertionFailed("clipboard changed outside this run before the next round")
        }
        ownedChangeCount = pasteboard.clearContents()
        guard pasteboard.setString(UUID().uuidString, forType: .string) else {
            throw RunnerError.assertionFailed("could not seed the clipboard with a stale-data sentinel")
        }
        ownedChangeCount = changeCount
        return changeCount
    }

    func trackCopiedPNG() {
        if pasteboard.types == [.png] { ownedChangeCount = changeCount }
    }

    func trackCopiedPNG(expectedChangeCount: Int, expectedPNG: Data) throws {
        guard pasteboard.types == [.png],
              WindowOutputParityCore.acceptsClipboardGeneration(
                before: cleanChangeCount, after: changeCount,
                expected: expectedPNG, actual: pasteboard.data(forType: .png)) else {
            throw RunnerError.assertionFailed("clipboard expected=verified-copy-generation actual=changed-or-replaced")
        }
        ownedChangeCount = expectedChangeCount
    }

    func restore() throws {
        guard let ownedChangeCount else { return }
        self.ownedChangeCount = nil
        guard ownedChangeCount == changeCount else {
            throw RunnerError.assertionFailed("clipboard changed outside this run; its current content was preserved")
        }
        pasteboard.clearContents()
        guard !original.isEmpty else { return }
        let items = original.map { representations in
            let item = NSPasteboardItem()
            for (type, data) in representations { item.setData(data, forType: type) }
            return item
        }
        guard pasteboard.writeObjects(items) else {
            throw RunnerError.assertionFailed("could not restore saved clipboard contents")
        }
    }
}
