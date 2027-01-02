import CoreGraphics

/// Where the menu bar panel goes: centred under the status item, kept fully on the icon's screen.
enum PanelPlacement {
    /// All rects are in AppKit screen coordinates (origin bottom-left).
    static func frame(iconRect: CGRect, panelSize: CGSize, visibleFrame: CGRect,
                      gap: CGFloat = 6, margin: CGFloat = 8) -> CGRect {
        let bounds = visibleFrame.insetBy(dx: margin, dy: margin)
        let width = min(panelSize.width, bounds.width)
        let top = min(iconRect.minY - gap, visibleFrame.maxY)
        let height = max(0, min(panelSize.height, top - bounds.minY))
        var x = iconRect.midX - width / 2
        x = min(max(x, bounds.minX), bounds.maxX - width)
        return CGRect(x: x, y: top - height, width: width, height: height)
    }
}
