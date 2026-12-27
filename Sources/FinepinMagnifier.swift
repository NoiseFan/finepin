// Copyright (c) 2026 ostapondo
// SPDX-License-Identifier: MIT
// Adapted for Finepin from the Plonk sources listed in NOTICE.

import AppKit
import CoreGraphics
import Foundation

/// Sampling scale for the region magnifier. Lower values show larger source pixels.
struct FinepinMagnifierZoom: Equatable {
    private static let range = 11...26
    static let standard = Self(pixelsPerRow: 18)

    let pixelsPerRow: Int

    /// Keep an odd-sized source neighborhood so the sampled pixel remains centered.
    var cells: Int { 2 * ((pixelsPerRow + 1) / 2) + 1 }

    func stepped(increasing: Bool) -> Self {
        let next = pixelsPerRow + (increasing ? -1 : 1)
        return Self(pixelsPerRow: min(Self.range.upperBound, max(Self.range.lowerBound, next)))
    }
}

/// Reads colors and source neighborhoods from the frozen display bitmap.
final class FinepinPixelSampler {
    struct Neighborhood {
        let image: CGImage
        let offset: CGPoint
    }

    private let image: CGImage
    private let pixelBounds: CGRect
    private lazy var colorContext: CGContext? = {
        guard let sRGB = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        return CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                         space: sRGB, bitmapInfo: format)
    }()

    init(image: CGImage) {
        self.image = image
        pixelBounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
    }

    /// Preserve the fractional source position so sub-pixel pointer movement redraws the grid.
    func position(at point: CGPoint, in area: CGRect) -> CGPoint? {
        guard !area.isEmpty, area.contains(point) else { return nil }
        return CGPoint(x: (point.x - area.minX) / area.width * pixelBounds.width,
                       y: (point.y - area.minY) / area.height * pixelBounds.height)
    }

    /// Return an uppercase sRGB value, undoing premultiplied alpha for translucent source pixels.
    func hex(at pixel: CGPoint) -> String? {
        let rect = CGRect(x: floor(pixel.x), y: floor(pixel.y), width: 1, height: 1)
        guard let source = image.cropping(to: rect), let colorContext,
              let bytes = colorContext.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        colorContext.setBlendMode(.copy)
        colorContext.draw(source, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let alpha = Int(bytes[3])
        guard alpha > 0 else { return nil }
        func channel(_ index: Int) -> Int { min(255, (Int(bytes[index]) * 255 + alpha / 2) / alpha) }
        return String(format: "#%02X%02X%02X", channel(0), channel(1), channel(2))
    }

    func neighborhood(around pixel: CGPoint, side: Int) -> Neighborhood? {
        let radius = CGFloat(side / 2)
        let requested = CGRect(x: floor(pixel.x) - radius, y: floor(pixel.y) - radius,
                               width: CGFloat(side), height: CGFloat(side))
        let available = requested.intersection(pixelBounds)
        guard !available.isNull, !available.isEmpty, let image = image.cropping(to: available) else { return nil }
        return Neighborhood(image: image, offset: CGPoint(x: available.minX - requested.minX,
                                                          y: available.minY - requested.minY))
    }
}

/// Copies only the canonical color format produced by `FinepinPixelSampler`.
enum FinepinColorCopy {
    @discardableResult
    static func copy(_ hex: String, to pasteboard: NSPasteboard = .general) -> Bool {
        guard hex.range(of: #"^#[0-9A-F]{6}$"#, options: .regularExpression) != nil else { return false }
        pasteboard.clearContents()
        return pasteboard.setString(hex, forType: .string)
    }
}

/// Computes a magnifier frame without touching the active screenshot entry or selection state.
enum FinepinMagnifierLayout {
    struct Placement: Equatable {
        let frame: CGRect
        let drawingOffset: CGPoint
    }

    /// Prefer a complete, safe, non-overlapping candidate, then the least-overlapping complete
    /// candidate, and finally the largest visible intersection. The drawing origin stays tied to
    /// the uncropped candidate so the crosshair remains on the pointer pixel.
    static func placement(size: CGSize, details: CGRect, near pointer: CGPoint, area: CGRect,
                          avoiding obstacle: CGRect?) -> Placement? {
        let gap: CGFloat = 10
        let left = pointer.x - gap - size.width
        let right = pointer.x + gap
        let above = pointer.y - gap - size.height
        let below = pointer.y + gap
        let origins = [(left, above), (right, above), (right, below), (left, below)]
        let candidates: [(full: CGRect, visible: CGRect)] = origins.compactMap { x, y in
            let full = CGRect(origin: CGPoint(x: x, y: y), size: size)
            let visible = full.intersection(area)
            return visible.isEmpty ? nil : (full, visible)
        }
        let safeArea = area.insetBy(dx: 5, dy: 5)

        func surface(_ rect: CGRect) -> CGFloat { rect.isEmpty ? 0 : rect.width * rect.height }
        func priority(_ candidate: (full: CGRect, visible: CGRect)) -> (Int, CGFloat, CGFloat) {
            let overlap = obstacle.map { surface($0.intersection(candidate.visible)) } ?? 0
            let safe = safeArea.contains(candidate.full)
            if safe && overlap == 0 { return (3, 0, 0) }
            if area.contains(candidate.full) { return (2, -overlap, safe ? 1 : 0) }

            let translatedDetails = details.offsetBy(dx: candidate.full.minX, dy: candidate.full.minY)
            let showsDetails = candidate.visible.contains(translatedDetails)
            return (showsDetails ? 1 : 0, surface(candidate.visible), -overlap)
        }

        guard let best = candidates.max(by: { priority($0) < priority($1) }) else { return nil }
        return Placement(frame: best.visible,
                         drawingOffset: CGPoint(x: best.full.minX - best.visible.minX,
                                                y: best.full.minY - best.visible.minY))
    }
}

/// AppKit view for a magnifier backed by one frozen display bitmap.
@MainActor
final class FinepinMagnifierView: NSView {
    static let contentSize: CGFloat = 120
    static let borderWidth: CGFloat = 2
    static let outerSize = CGSize(width: contentSize + 2 * borderWidth,
                                  height: contentSize + 2 * borderWidth)

    private static let centerMark = CGRect(x: outerSize.width / 2 - 2, y: outerSize.height / 2 - 2,
                                           width: 4, height: 4)
    private static let badgeBorder: CGFloat = 2
    private static let badgeHeight: CGFloat = 14
    private static let badgeTextInset = badgeBorder + 6
    private static let hexStyle: [NSAttributedString.Key: Any] = [
        .font: NSFont(name: "Inter-Regular", size: 10) ?? NSFont.systemFont(ofSize: 10),
        .foregroundColor: NSColor.white,
    ]

    private let sampler: FinepinPixelSampler
    private var pixel: CGPoint?
    private var pointerInPixel = CGPoint.zero
    private var sampledHex: String?
    private var colorLabel: (text: NSAttributedString, size: CGSize)?
    private var neighborhood: FinepinPixelSampler.Neighborhood?
    private var zoom = FinepinMagnifierZoom.standard
    private var drawingOffset = CGPoint.zero

    var hex: String? { isHidden ? nil : sampledHex }
    var showsHex = true {
        didSet { if oldValue != showsHex { needsDisplay = true } }
    }

    init(image: CGImage) {
        sampler = FinepinPixelSampler(image: image)
        super.init(frame: CGRect(origin: .zero, size: Self.outerSize))
        hide()
    }

    required init?(coder: NSCoder) { nil }
    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func hide() { isHidden = true }

    func update(at point: CGPoint, in area: CGRect, avoiding obstacle: CGRect?, zoom: FinepinMagnifierZoom) {
        guard let position = sampler.position(at: point, in: area) else { return hide() }
        let nextPixel = CGPoint(x: floor(position.x), y: floor(position.y))
        let offsetInPixel = CGPoint(x: position.x - nextPixel.x, y: position.y - nextPixel.y)
        if pointerInPixel != offsetInPixel {
            pointerInPixel = offsetInPixel
            needsDisplay = true
        }
        if pixel != nextPixel {
            sampledHex = sampler.hex(at: nextPixel)
            colorLabel = sampledHex.map { hex in
                let digits = hex.dropFirst()
                let grouped = "#\(digits.prefix(2)) \(digits.dropFirst(2).prefix(2)) \(digits.suffix(2))"
                let label = NSAttributedString(string: grouped, attributes: Self.hexStyle)
                return (label, label.size())
            }
        }
        if pixel != nextPixel || self.zoom != zoom {
            pixel = nextPixel
            neighborhood = sampler.neighborhood(around: nextPixel, side: zoom.cells)
            self.zoom = zoom
            needsDisplay = true
        }

        var details = Self.centerMark
        if showsHex, let colorLabel {
            details = details.union(Self.badgeFrame(textWidth: colorLabel.size.width))
        }
        guard let placement = FinepinMagnifierLayout.placement(size: Self.outerSize, details: details,
                                                                 near: point, area: area,
                                                                 avoiding: obstacle) else { return hide() }
        if frame.size != placement.frame.size || drawingOffset != placement.drawingOffset {
            drawingOffset = placement.drawingOffset
            needsDisplay = true
        }
        frame = placement.frame
        isHidden = false
    }

    func setZoom(_ zoom: FinepinMagnifierZoom) {
        guard let pixel, self.zoom != zoom else { return }
        neighborhood = sampler.neighborhood(around: pixel, side: zoom.cells)
        self.zoom = zoom
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let context = NSGraphicsContext.current?.cgContext, let neighborhood else { return }
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: bounds)
        let panel = CGRect(origin: drawingOffset, size: Self.outerSize)
        let viewport = panel.insetBy(dx: Self.borderWidth, dy: Self.borderWidth)
        drawPixels(neighborhood, in: viewport, context: context)

        let blue = NSColor.systemBlue
        context.setStrokeColor(blue.cgColor)
        drawCrosshair(in: viewport, color: blue, context: context)
        let outline = panel.insetBy(dx: Self.borderWidth / 2, dy: Self.borderWidth / 2)
        context.stroke(outline, width: Self.borderWidth)

        guard showsHex, let colorLabel else { return }
        let labelSize = colorLabel.size
        let badge = Self.badgeFrame(textWidth: labelSize.width).offsetBy(dx: drawingOffset.x, dy: drawingOffset.y)
        context.setFillColor(CGColor(srgbRed: 34 / 255, green: 34 / 255, blue: 34 / 255, alpha: 1))
        context.fill(badge)
        context.stroke(badge.insetBy(dx: Self.badgeBorder / 2, dy: Self.badgeBorder / 2), width: Self.badgeBorder)
        colorLabel.text.draw(at: CGPoint(x: badge.minX + Self.badgeTextInset,
                                         y: badge.midY - labelSize.height / 2))
    }

    private static func badgeFrame(textWidth: CGFloat) -> CGRect {
        let width = ceil(textWidth) + 2 * badgeTextInset
        let inset = borderWidth / 2
        return CGRect(x: outerSize.width - inset - width, y: outerSize.height - inset - badgeHeight,
                      width: width, height: badgeHeight)
    }

    private func drawPixels(_ neighborhood: FinepinPixelSampler.Neighborhood, in viewport: CGRect,
                            context: CGContext) {
        let cell = viewport.width / CGFloat(zoom.pixelsPerRow)
        let radius = CGFloat(zoom.cells / 2)
        let image = neighborhood.image
        let patch = CGRect(x: viewport.midX - (radius + pointerInPixel.x - neighborhood.offset.x) * cell,
                           y: viewport.midY - (radius + pointerInPixel.y - neighborhood.offset.y) * cell,
                           width: CGFloat(image.width) * cell, height: CGFloat(image.height) * cell)
        context.saveGState()
        context.clip(to: viewport)
        context.setFillColor(NSColor(calibratedWhite: 0.2, alpha: 1).cgColor)
        context.fill(viewport)
        context.translateBy(x: patch.minX, y: patch.maxY)
        context.scaleBy(x: 1, y: -1)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(origin: .zero, size: patch.size))
        context.restoreGState()
    }

    private func drawCrosshair(in viewport: CGRect, color: NSColor, context: CGContext) {
        let center = Self.centerMark.offsetBy(dx: drawingOffset.x, dy: drawingOffset.y)
        context.setFillColor(color.withAlphaComponent(0.12).cgColor)
        context.fill([
            CGRect(x: viewport.minX, y: center.minY, width: center.minX - viewport.minX, height: center.height),
            CGRect(x: center.maxX, y: center.minY, width: viewport.maxX - center.maxX, height: center.height),
            CGRect(x: center.minX, y: viewport.minY, width: center.width, height: center.minY - viewport.minY),
            CGRect(x: center.minX, y: center.maxY, width: center.width, height: viewport.maxY - center.maxY),
        ])
        context.stroke(center.insetBy(dx: 0.25, dy: 0.25), width: 0.5)
    }
}
