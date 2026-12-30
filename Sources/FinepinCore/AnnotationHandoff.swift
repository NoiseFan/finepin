import Foundation

public struct AnnotationHandoff: Codable, Equatable, Sendable {
    public static let currentSchemaVersion = 1

    public enum Surface: String, Codable, Sendable {
        case quickActions
        case pin
        case editor
    }

    public enum Focus: String, Codable, Sendable {
        case canvas
        case annotationInput
    }

    public enum Tool: String, Codable, Sendable {
        case line
        case arrow
        case pen
        case highlighter
        case text
        case rectangle
        case ellipse
        case mosaic
        case regionHighlight
        case stepNumber
    }

    public struct PixelSize: Codable, Equatable, Sendable {
        public let width: Int
        public let height: Int

        public init(width: Int, height: Int) throws {
            guard width > 0, height > 0 else {
                throw ValidationError.invalidImageSize
            }
            self.width = width
            self.height = height
        }

        private enum CodingKeys: String, CodingKey { case width, height }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(width: container.decode(Int.self, forKey: .width),
                          height: container.decode(Int.self, forKey: .height))
        }
    }

    public struct PixelRect: Codable, Equatable, Sendable {
        public let x: Double
        public let y: Double
        public let width: Double
        public let height: Double

        public init(x: Double, y: Double, width: Double, height: Double) throws {
            guard x.isFinite, y.isFinite, width.isFinite, height.isFinite,
                  x >= 0, y >= 0, width > 0, height > 0 else {
                throw ValidationError.invalidSelection
            }
            self.x = x
            self.y = y
            self.width = width
            self.height = height
        }

        fileprivate func fits(in imageSize: PixelSize) -> Bool {
            width <= Double(imageSize.width) - x && height <= Double(imageSize.height) - y
        }

        private enum CodingKeys: String, CodingKey { case x, y, width, height }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(
                x: container.decode(Double.self, forKey: .x),
                y: container.decode(Double.self, forKey: .y),
                width: container.decode(Double.self, forKey: .width),
                height: container.decode(Double.self, forKey: .height)
            )
        }
    }

    public struct History: Codable, Equatable, Sendable {
        public let revision: UInt64
        public let undoCount: Int
        public let redoCount: Int
        public let encodedAnnotations: Data

        public init(revision: UInt64, undoCount: Int, redoCount: Int, encodedAnnotations: Data) throws {
            guard undoCount >= 0, redoCount >= 0 else {
                throw ValidationError.invalidHistory
            }
            self.revision = revision
            self.undoCount = undoCount
            self.redoCount = redoCount
            self.encodedAnnotations = encodedAnnotations
        }

        private enum CodingKeys: String, CodingKey { case revision, undoCount, redoCount, encodedAnnotations }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(
                revision: container.decode(UInt64.self, forKey: .revision),
                undoCount: container.decode(Int.self, forKey: .undoCount),
                redoCount: container.decode(Int.self, forKey: .redoCount),
                encodedAnnotations: container.decode(Data.self, forKey: .encodedAnnotations)
            )
        }
    }

    public struct Style: Codable, Equatable, Sendable {
        public let tool: Tool
        public let colorHex: String
        public let fontSize: Double

        public init(tool: Tool, colorHex: String, fontSize: Double) throws {
            guard colorHex.wholeMatch(of: /#[0-9A-Fa-f]{6}/) != nil,
                  fontSize.isFinite, fontSize >= 8, fontSize <= 144 else {
                throw ValidationError.invalidStyle
            }
            self.tool = tool
            self.colorHex = colorHex.uppercased()
            self.fontSize = fontSize
        }

        private enum CodingKeys: String, CodingKey { case tool, colorHex, fontSize }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(
                tool: container.decode(Tool.self, forKey: .tool),
                colorHex: container.decode(String.self, forKey: .colorHex),
                fontSize: container.decode(Double.self, forKey: .fontSize)
            )
        }
    }

    public struct Draft: Codable, Equatable, Sendable {
        public let annotationID: UUID?
        public let text: String
        public let cursorOffset: Int
        public let selectionStart: Int?
        public let selectionLength: Int
        public let style: Style

        public init(annotationID: UUID?, text: String, cursorOffset: Int,
                    selectionStart: Int? = nil, selectionLength: Int = 0, style: Style) throws {
            guard style.tool == .text || (style.tool == .stepNumber && annotationID != nil) else { throw ValidationError.invalidStyle }
            let units = text.utf16
            let textLength = units.count
            func isBoundary(_ offset: Int) -> Bool {
                guard (0...textLength).contains(offset) else { return false }
                let index = units.index(units.startIndex, offsetBy: offset)
                return index.samePosition(in: text.unicodeScalars) != nil
            }
            guard isBoundary(cursorOffset), selectionLength >= 0 else {
                throw ValidationError.invalidDraftSelection
            }
            if let selectionStart {
                guard isBoundary(selectionStart),
                      selectionLength <= textLength - selectionStart,
                      isBoundary(selectionStart + selectionLength) else {
                    throw ValidationError.invalidDraftSelection
                }
            } else if selectionLength != 0 {
                throw ValidationError.invalidDraftSelection
            }
            self.annotationID = annotationID
            self.text = text
            self.cursorOffset = cursorOffset
            self.selectionStart = selectionStart
            self.selectionLength = selectionLength
            self.style = style
        }

        private enum CodingKeys: String, CodingKey {
            case annotationID
            case text
            case cursorOffset
            case selectionStart
            case selectionLength
            case style
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            try self.init(
                annotationID: container.decodeIfPresent(UUID.self, forKey: .annotationID),
                text: container.decode(String.self, forKey: .text),
                cursorOffset: container.decode(Int.self, forKey: .cursorOffset),
                selectionStart: container.decodeIfPresent(Int.self, forKey: .selectionStart),
                selectionLength: container.decode(Int.self, forKey: .selectionLength),
                style: container.decode(Style.self, forKey: .style)
            )
        }
    }

    public enum ValidationError: Error, Equatable {
        case invalidImageSize
        case invalidSelection
        case selectionOutsideImage
        case invalidHistory
        case invalidStyle
        case invalidDraftSelection
        case identicalSurfaces
        case sourceNotDismissed
        case destinationNotFocused
        case unsupportedSchema
    }

    public let schemaVersion: Int
    public let sessionID: UUID
    public let source: Surface
    public let destination: Surface
    public let imageSize: PixelSize
    public let selection: PixelRect
    public let history: History
    public let draft: Draft?
    public let style: Style
    public let focus: Focus
    public let sourceDismissed: Bool
    public let destinationFocused: Bool

    private enum CodingKeys: String, CodingKey {
        case schemaVersion
        case sessionID
        case source
        case destination
        case imageSize
        case selection
        case history
        case draft
        case style
        case focus
        case sourceDismissed
        case destinationFocused
    }

    public init(sessionID: UUID, source: Surface, destination: Surface, imageSize: PixelSize,
                selection: PixelRect, history: History, draft: Draft?, style: Style,
                focus: Focus, sourceDismissed: Bool = true, destinationFocused: Bool = true) throws {
        guard source != destination else {
            throw ValidationError.identicalSurfaces
        }
        guard selection.fits(in: imageSize) else {
            throw ValidationError.selectionOutsideImage
        }
        guard sourceDismissed else {
            throw ValidationError.sourceNotDismissed
        }
        guard destinationFocused else {
            throw ValidationError.destinationNotFocused
        }
        guard (draft == nil && focus == .canvas) || (draft != nil && focus == .annotationInput) else {
            throw ValidationError.invalidDraftSelection
        }
        self.schemaVersion = Self.currentSchemaVersion
        self.sessionID = sessionID
        self.source = source
        self.destination = destination
        self.imageSize = imageSize
        self.selection = selection
        self.history = history
        self.draft = draft
        self.style = style
        self.focus = focus
        self.sourceDismissed = sourceDismissed
        self.destinationFocused = destinationFocused
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        guard try container.decode(Int.self, forKey: .schemaVersion) == Self.currentSchemaVersion else {
            throw ValidationError.unsupportedSchema
        }
        try self.init(
            sessionID: container.decode(UUID.self, forKey: .sessionID),
            source: container.decode(Surface.self, forKey: .source),
            destination: container.decode(Surface.self, forKey: .destination),
            imageSize: container.decode(PixelSize.self, forKey: .imageSize),
            selection: container.decode(PixelRect.self, forKey: .selection),
            history: container.decode(History.self, forKey: .history),
            draft: container.decodeIfPresent(Draft.self, forKey: .draft),
            style: container.decode(Style.self, forKey: .style),
            focus: container.decode(Focus.self, forKey: .focus),
            sourceDismissed: container.decode(Bool.self, forKey: .sourceDismissed),
            destinationFocused: container.decode(Bool.self, forKey: .destinationFocused)
        )
    }
}
