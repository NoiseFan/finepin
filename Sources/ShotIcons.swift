import AppKit

/// Finepin's shared screenshot icon loader.
///
/// SVGs are copied into the signed app bundle by `scripts/build.sh`. Every
/// loaded image is made a template image so the toolbar controls own tinting.
enum ShotIcons {
    static let close = load("Close")
    static let pin = load("Pin")
    static let undo = load("Undo")
    static let redo = load("Redo")

    static let tools: [ShotToolbar.Tool: NSImage?] = [
        .rectangle: load("Rectangle"),
        .circle: load("Circle"),
        .line: load("Line"),
        .arrow: load("Arrow"),
        .pen: load("Pen"),
        .highlighter: load("Highlighter"),
        .mosaic: load("Mosaic"),
        .regionHighlight: load("RegionHighlight"),
        .text: load("Text"),
        .number: load("Number"),
    ]

    static let outputs: [ShotToolbar.Output: NSImage?] = [
        .editor: load("OpenInEditor"),
        .save: load("SaveToFolder"),
        .saveAs: load("Download"),
        .copy: load("Copy"),
    ]

    static func load(_ name: String, templateSide: CGFloat? = nil) -> NSImage? {
        guard let url = Bundle.main.url(forResource: name, withExtension: "svg", subdirectory: "icon"),
              let image = NSImage(contentsOf: url) else {
            return nil
        }
        image.isTemplate = true
        if let templateSide {
            image.size = CGSize(width: templateSide, height: templateSide)
        }
        return image
    }
}
