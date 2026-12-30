import CoreGraphics

/// Presentation only. The session owns mode changes, retries and notice expiry.
enum ScrollPreviewState: CaseIterable {
    case preparing, manual, automatic, paused, stalled, targetLeft
    case bottom, imageLimit, interrupted, generating

    func toolbarState(hasImage: Bool) -> ShotToolbarState {
        guard hasImage, self != .preparing, self != .generating else { return ShotToolbarState() }
        switch self {
        case .manual, .automatic, .stalled, .targetLeft:
            return ShotToolbarState(canScroll: true, canOutput: true)
        default:
            return ShotToolbarState(canOutput: true)
        }
    }
}

/// Unflipped AppKit points. The locked selection determines the side so that
/// a tall image shrinking against the top edge will not jump across the screen.
enum ScrollPreviewLayout {
    static func frame(imageSize: CGSize, beside selection: CGRect, in visible: CGRect,
                      avoiding controls: [CGRect] = []) -> CGRect {
        let area = selection.intersection(visible)
        guard imageSize.width > 0, imageSize.height > 0, !area.isEmpty else { return .zero }
        let gap: CGFloat = 12
        let width = min(160, max(48, selection.width / 3), imageSize.width)
        let right = selection.maxX + gap
        let left = selection.minX - gap
        let aspect = imageSize.width / imageSize.height

        func fit(x: CGFloat, y: CGFloat, maxWidth: CGFloat, top: CGFloat, alignRight: Bool) -> CGRect {
            let column = CGRect(x: alignRight ? x - maxWidth : x, y: y,
                                width: maxWidth, height: top - y)
            let ceiling = controls.filter { !$0.isEmpty && $0.intersects(column) }.reduce(top) { min($0, $1.minY - 8) }
            guard maxWidth > 0, ceiling > y else { return .zero }
            let w = min(maxWidth, (ceiling - y) * aspect)
            let h = min(ceiling - y, maxWidth / aspect)
            return CGRect(x: alignRight ? x - w : x, y: y, width: w, height: h)
        }

        if right + width <= visible.maxX {
            let frame = fit(x: right, y: area.minY, maxWidth: width, top: visible.maxY, alignRight: false)
            if !frame.isEmpty { return frame }
        }
        if left - width >= visible.minX {
            let frame = fit(x: left, y: area.minY, maxWidth: width, top: visible.maxY, alignRight: true)
            if !frame.isEmpty { return frame }
        }
        return fit(x: area.maxX - gap, y: area.minY + gap, maxWidth: min(width * 0.75, area.width - gap),
                   top: area.maxY, alignRight: true)
    }

    static func noticeFrame(size: CGSize, beside toolbar: CGRect, in visible: CGRect) -> CGRect {
        let gap: CGFloat = 8
        let y = min(visible.maxY - size.height, max(visible.minY, toolbar.midY - size.height / 2))
        let left = toolbar.minX - gap - size.width
        if left >= visible.minX {
            return CGRect(origin: CGPoint(x: left, y: y), size: size)
        }
        if toolbar.maxX + gap + size.width <= visible.maxX {
            return CGRect(origin: CGPoint(x: toolbar.maxX + gap, y: y), size: size)
        }
        let below = toolbar.minY - gap - size.height
        let x = max(visible.minX, toolbar.maxX - size.width)
        // If the bottom is crowded, keep the inset preview's lower anchor free.
        let fallback = below >= visible.minY ? below : visible.maxY - size.height
        return CGRect(origin: CGPoint(x: x, y: fallback), size: size)
    }
}
