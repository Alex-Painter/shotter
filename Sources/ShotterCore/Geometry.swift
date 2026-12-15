import CoreGraphics

/// Math for the area-selection overlay. All rects are in a top-left-origin
/// coordinate space (points), matching the overlay's flipped view.
public enum SelectionGeometry {
    /// The selection rectangle for a drag from `anchor` to `current`.
    /// - square: Shift held, lock to 1:1.
    /// - fromCenter: Option held, `anchor` is the center rather than a corner.
    public static func rect(anchor: CGPoint, current: CGPoint,
                            square: Bool = false, fromCenter: Bool = false) -> CGRect {
        var dx = current.x - anchor.x
        var dy = current.y - anchor.y
        if square {
            let side = max(abs(dx), abs(dy))
            dx = dx < 0 ? -side : side
            dy = dy < 0 ? -side : side
        }
        if fromCenter {
            return CGRect(x: anchor.x - abs(dx), y: anchor.y - abs(dy),
                          width: abs(dx) * 2, height: abs(dy) * 2)
        }
        return CGRect(x: min(anchor.x, anchor.x + dx), y: min(anchor.y, anchor.y + dy),
                      width: abs(dx), height: abs(dy))
    }

    /// Snap a rect to whole points so the crop lands on pixel edges.
    public static func integral(_ r: CGRect) -> CGRect {
        let x = r.minX.rounded(), y = r.minY.rounded()
        return CGRect(x: x, y: y, width: (r.maxX.rounded() - x), height: (r.maxY.rounded() - y))
    }

    /// Clamp a rect so it lies inside `bounds`. Size is kept when possible
    /// (used for moving a selection with Space).
    public static func clampMove(_ r: CGRect, into bounds: CGRect) -> CGRect {
        var o = r.origin
        o.x = min(max(o.x, bounds.minX), bounds.maxX - r.width)
        o.y = min(max(o.y, bounds.minY), bounds.maxY - r.height)
        return CGRect(origin: o, size: r.size)
    }

    public static func clampPoint(_ p: CGPoint, into bounds: CGRect) -> CGPoint {
        CGPoint(x: min(max(p.x, bounds.minX), bounds.maxX),
                y: min(max(p.y, bounds.minY), bounds.maxY))
    }

    /// Convert a rect in points to a pixel rect in an image captured at `scale`,
    /// clipped to the image.
    public static func pixelRect(_ r: CGRect, scale: CGFloat, imageSize: CGSize) -> CGRect {
        let px = CGRect(x: (r.minX * scale).rounded(), y: (r.minY * scale).rounded(),
                        width: (r.width * scale).rounded(), height: (r.height * scale).rounded())
        return px.intersection(CGRect(origin: .zero, size: imageSize))
    }

    /// Where to put the magnifier so it stays on screen: below-right of the
    /// cursor, flipping to the other side near edges.
    public static func magnifierOrigin(cursor: CGPoint, size: CGSize, bounds: CGRect, gap: CGFloat = 24) -> CGPoint {
        var x = cursor.x + gap
        var y = cursor.y + gap
        if x + size.width > bounds.maxX { x = cursor.x - gap - size.width }
        if y + size.height > bounds.maxY { y = cursor.y - gap - size.height }
        return CGPoint(x: max(bounds.minX, x), y: max(bounds.minY, y))
    }

    /// Fit `content` into `container` keeping aspect ratio, never upscaling.
    public static func fitScale(content: CGSize, container: CGSize) -> CGFloat {
        guard content.width > 0, content.height > 0 else { return 1 }
        return min(1, min(container.width / content.width, container.height / content.height))
    }
}
