import AppKit

/// Loads Finepin's bundled screenshot SVGs as template images.
enum ShotIcons {
    static let expectedSVGNames = [
        "Arrow", "AspectRatioLock", "AspectRatioUnlock", "Circle", "Close", "Copy",
        "Download", "Highlighter", "Line", "Mosaic", "Number", "OpenInEditor",
        "Pen", "Pin", "RecognizeText", "Rectangle", "Redo", "RegionHighlight",
        "SaveToFolder", "ScrollingCapture", "Text", "Undo"
    ]

    private static let toolFiles: [ShotToolbarTool: String] = [
        .rectangle: "Rectangle", .circle: "Circle", .line: "Line", .arrow: "Arrow",
        .pen: "Pen", .highlighter: "Highlighter", .mosaic: "Mosaic",
        .regionHighlight: "RegionHighlight", .text: "Text", .number: "Number"
    ]

    private static let outputFiles: [ShotToolbarOutput: String] = [
        .editor: "OpenInEditor", .save: "SaveToFolder", .saveAs: "Download", .copy: "Copy"
    ]

    static func load(tool: ShotToolbarTool) -> NSImage? {
        load(named: toolFiles[tool])
    }

    static func load(output: ShotToolbarOutput) -> NSImage? {
        load(named: outputFiles[output])
    }

    static func load(named name: String?) -> NSImage? {
        guard let name else { return nil }
        guard let url = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "icon"),
              let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        image.size = NSSize(width: ShotToolbarLayout.iconSide, height: ShotToolbarLayout.iconSide)
        return image
    }

    static func allExpectedResourcesExist(at directory: URL) -> Bool {
        expectedSVGNames.allSatisfy { name in
            let url = directory.appendingPathComponent("\(name).svg")
            return FileManager.default.fileExists(atPath: url.path)
                && ((try? Data(contentsOf: url))?.contains(Data("<svg".utf8)) == true)
        }
    }
}
