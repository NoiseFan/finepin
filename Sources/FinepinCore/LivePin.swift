import CoreGraphics
import Foundation

enum PinMode: String, CaseIterable {
    case still = "static"
    case live = "dynamic"
}

struct PinPreferences {
    let defaults: UserDefaults
    private let key = "capture.pin.mode"

    init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    var mode: PinMode {
        get { defaults.string(forKey: key).flatMap(PinMode.init(rawValue:)) ?? .still }
        nonmutating set { defaults.set(newValue.rawValue, forKey: key) }
    }
}

/// ScreenCaptureKit uses top-left display points. Markup always uses
/// top-left crop pixels. The moving preview never contributes to either.
struct PinSource: Equatable {
    let displayID: CGDirectDisplayID
    let displaySize: CGSize
    let imageSize: CGSize
    let selection: CGRect
    let signature: PinDisplaySignature?

    init?(displayID: CGDirectDisplayID, displaySize: CGSize, imageSize: CGSize, selection: CGRect,
          signature: PinDisplaySignature? = nil) {
        let full = CGRect(origin: .zero, size: imageSize)
        guard displaySize.width > 0, displaySize.height > 0, full.contains(selection),
              !selection.isEmpty, selection.integral == selection else { return nil }
        if let signature, signature.id != displayID || signature.frame.size != displaySize { return nil }
        self.signature = signature
        self.displayID = displayID
        self.displaySize = displaySize
        self.imageSize = imageSize
        self.selection = selection
    }

    var sourceRect: CGRect {
        selection.applying(CGAffineTransform(scaleX: displaySize.width / imageSize.width,
                                               y: displaySize.height / imageSize.height))
    }

}

/// Only a fully composed image can enter a preview. The original is kept
/// separately for edits and for re-sampling redactions on subsequent frames.
struct PinFrame {
    let document: EditorDocument
    let preview: CGImage

    init?(_ document: EditorDocument) {
        guard let preview = document.renderedImage() else { return nil }
        self.preview = preview
        self.document = document
    }

    init?(sample: CGImage, source: PinSource, markup: ShapeMarkup, scale: CGFloat) {
        guard sample.width == Int(source.selection.width), sample.height == Int(source.selection.height) else { return nil }
        // Only the selected pixels are captured. Clamp samples at their edges
        // while retaining the phase of the original full-display grid.
        let mosaic = MosaicSource(image: sample, origin: source.selection.origin)
        var document = EditorDocument(crop: sample, scale: scale, mosaic: mosaic)
        document.markup = markup
        self.init(document)
    }
}
