import Foundation
import SwiftParser
import SwiftSyntax

// One existing use per exact file and statement. Remove entries as the
// corresponding code changes. Moving a line never grants another use.
var existing: Set<String> = [
    // AppKit content, pin surface and font set up by their owners.
    "CaptureSettingsView.swift:return card.contentView!",
    "ScreenshotEditor.swift:let content = window.contentView!",
    "PinWindow.swift:private var imageView: PinSurface { contentView as! PinSurface }",
    "SelectionSizeControl.swift:let font = width.font!",
    // Core Foundation bridge guarded by AXUIElementGetTypeID.
    "ScrollWheelDelivery.swift:return (value as! AXUIElement)",
    // Existing pixel buffers and system color/font lookups.
    "FinepinCore/ScrollStitchMatcher.swift:let a = current.baseAddress! + offset",
    "FinepinCore/ScrollStitchMatcher.swift:let b = previous.baseAddress! + offset + shift * width * 4",
    "FinepinCore/ScrollStitcher.swift:(output + baseRow * width * 4).copyMemory(from: source.baseAddress!, byteCount: rows.count)",
    "FinepinCore/EditorDocument.swift:bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,",
    "FinepinCore/TextAnnotation.swift:let font = CTFontCreateUIFontForLanguage(.system, CGFloat(style.width) * captureScale, nil)!",
    "LivePinStream.swift:colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!) else {",
]

let directory = CommandLine.arguments[1]
var failed = false
for file in CommandLine.arguments.dropFirst(2) {
    let path = String(file.dropFirst(directory.count + 1))
    let source: String
    do {
        source = try String(contentsOfFile: file, encoding: .utf8)
    } catch {
        print("\(file): error: \(error)")
        exit(1)
    }
    let tree = Parser.parse(source: source)
    guard !tree.hasError else {
        print("\(file): error: SwiftParser could not check force operations")
        failed = true
        continue
    }
    let locations = SourceLocationConverter(fileName: file, tree: tree)
    // SwiftParser distinguishes postfix force tokens from prefix !, !=,
    // comments and string segments, including interpolated expressions.
    for token in tree.tokens(viewMode: .sourceAccurate) where token.tokenKind == .exclamationMark {
        let location = locations.location(for: token.positionAfterSkippingLeadingTrivia)
        let line = locations.sourceLines[location.line - 1].trimmingCharacters(in: .whitespacesAndNewlines)
        if existing.remove("\(path):\(line)") != nil { continue }
        print("\(file):\(location.line):\(location.column): error: [no-force] unsafe force operation in \(line)")
        failed = true
    }
}
if failed { exit(1) }
