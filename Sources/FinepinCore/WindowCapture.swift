import CoreGraphics

/// Insets around a window's content that belong to its native shadow.
/// Values are expressed in screen points and are allowed to be zero.
struct FinepinWindowShadowInsets: Equatable {
    let top: CGFloat
    let leading: CGFloat
    let bottom: CGFloat
    let trailing: CGFloat

    static let zero = Self(uncheckedTop: 0, leading: 0, bottom: 0, trailing: 0)

    private init(uncheckedTop top: CGFloat, leading: CGFloat, bottom: CGFloat, trailing: CGFloat) {
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }

    init(top: CGFloat = 0, leading: CGFloat = 0, bottom: CGFloat = 0, trailing: CGFloat = 0) throws {
        let values = [top, leading, bottom, trailing]
        guard values.allSatisfy({ $0.isFinite && $0 >= 0 }) else {
            throw FinepinWindowCapturePlan.Error.invalidShadowInsets
        }
        self.top = top
        self.leading = leading
        self.bottom = bottom
        self.trailing = trailing
    }
}

/// A window frozen at the time the capture picker was opened.
/// `contentFrame` uses the global screen point coordinate space.
struct FinepinWindowCaptureWindow: Equatable {
    let id: UInt32
    let contentFrame: CGRect
    let shadowInsets: FinepinWindowShadowInsets

    init(id: UInt32, contentFrame: CGRect,
         shadowInsets: FinepinWindowShadowInsets = .zero) throws {
        guard id != 0,
              contentFrame.origin.x.isFinite,
              contentFrame.origin.y.isFinite,
              contentFrame.size.width.isFinite,
              contentFrame.size.height.isFinite,
              contentFrame.width > 0,
              contentFrame.height > 0 else {
            throw FinepinWindowCapturePlan.Error.invalidWindowBounds(id)
        }
        self.id = id
        self.contentFrame = contentFrame
        self.shadowInsets = shadowInsets
    }

    var renderedFrame: CGRect {
        CGRect(x: contentFrame.minX - shadowInsets.leading,
               y: contentFrame.minY - shadowInsets.bottom,
               width: contentFrame.width + shadowInsets.leading + shadowInsets.trailing,
               height: contentFrame.height + shadowInsets.top + shadowInsets.bottom)
    }
}

/// Placement of one complete window image in the composed canvas.
struct FinepinWindowCapturePlacement: Equatable {
    let id: UInt32
    let contentFrame: CGRect
    let renderedFrame: CGRect
    let canvasOrigin: CGPoint
}

/// A validated, back-to-front plan for composing one or more complete windows.
/// The caller supplies windows in back-to-front order from the frozen window list.
struct FinepinWindowCapturePlan: Equatable {
    enum Error: Swift.Error, Equatable {
        case emptySelection
        case duplicateWindowID(UInt32)
        case missingWindowMetadata(UInt32)
        case closedWindow(UInt32)
        case invalidWindowBounds(UInt32)
        case invalidShadowInsets
    }

    /// The opaque background required between selected windows and beneath shadows.
    static let backgroundSRGBHex = "#FFFFFF"

    let windowsBackToFront: [FinepinWindowCaptureWindow]
    let canvasBounds: CGRect
    let placements: [FinepinWindowCapturePlacement]

    init(windowsBackToFront: [FinepinWindowCaptureWindow], selectedIDs: Set<UInt32>,
         availableWindowIDs: Set<UInt32>? = nil) throws {
        guard !selectedIDs.isEmpty else { throw Error.emptySelection }

        var seen = Set<UInt32>()
        for window in windowsBackToFront where !seen.insert(window.id).inserted {
            throw Error.duplicateWindowID(window.id)
        }

        let metadataIDs = Set(windowsBackToFront.map(\.id))
        for id in selectedIDs where !metadataIDs.contains(id) {
            throw Error.missingWindowMetadata(id)
        }
        if let availableWindowIDs {
            for id in selectedIDs where !availableWindowIDs.contains(id) {
                throw Error.closedWindow(id)
            }
        }

        let selected = windowsBackToFront.filter { selectedIDs.contains($0.id) }
        guard selected.count == selectedIDs.count else {
            throw Error.missingWindowMetadata(selectedIDs.subtracting(metadataIDs).first ?? 0)
        }
        let canvas = selected.map(\.renderedFrame).reduce(CGRect.null) { $0.union($1) }
        guard canvas.isFinite, !canvas.isNull, canvas.width > 0, canvas.height > 0 else {
            throw Error.invalidWindowBounds(selected[0].id)
        }

        self.windowsBackToFront = selected
        self.canvasBounds = canvas
        self.placements = selected.map {
            FinepinWindowCapturePlacement(
                id: $0.id,
                contentFrame: $0.contentFrame,
                renderedFrame: $0.renderedFrame,
                canvasOrigin: CGPoint(x: $0.renderedFrame.minX - canvas.minX,
                                      y: $0.renderedFrame.minY - canvas.minY))
        }
    }
}

private extension CGRect {
    var isFinite: Bool {
        origin.x.isFinite && origin.y.isFinite && size.width.isFinite && size.height.isFinite
    }
}
