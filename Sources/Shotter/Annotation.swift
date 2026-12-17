import AppKit
import ShotterCore

enum Tool: String, CaseIterable {
    case select, arrow, rectangle, filledRectangle, ellipse, line, text, pencil, highlighter, counter, redact, spotlight, crop

    /// Single-key shortcuts, the same letters CleanShot users know.
    var key: Character {
        switch self {
        case .select: return "v"
        case .arrow: return "a"
        case .rectangle: return "r"
        case .filledRectangle: return "f"
        case .ellipse: return "e"
        case .line: return "l"
        case .text: return "t"
        case .pencil: return "d"
        case .highlighter: return "m"
        case .counter: return "c"
        case .redact: return "p"
        case .spotlight: return "h"
        case .crop: return "k"
        }
    }

    var title: String {
        switch self {
        case .select: return "Select and move"
        case .arrow: return "Arrow"
        case .rectangle: return "Rectangle"
        case .filledRectangle: return "Filled rectangle"
        case .ellipse: return "Ellipse"
        case .line: return "Line"
        case .text: return "Text"
        case .pencil: return "Pencil"
        case .highlighter: return "Highlighter"
        case .counter: return "Counter"
        case .redact: return "Redact (pixelate, blur, black out)"
        case .spotlight: return "Spotlight"
        case .crop: return "Crop"
        }
    }

    var symbol: String {
        switch self {
        case .select: return "cursorarrow"
        case .arrow: return "arrow.up.right"
        case .rectangle: return "rectangle"
        case .filledRectangle: return "rectangle.fill"
        case .ellipse: return "circle"
        case .line: return "line.diagonal"
        case .text: return "textformat"
        case .pencil: return "scribble"
        case .highlighter: return "highlighter"
        case .counter: return "1.circle"
        case .redact: return "eye.slash"
        case .spotlight: return "flashlight.on.fill"
        case .crop: return "crop"
        }
    }

    var kind: Annotation.Kind? {
        switch self {
        case .arrow: return .arrow
        case .rectangle: return .rectangle
        case .filledRectangle: return .filledRectangle
        case .ellipse: return .ellipse
        case .line: return .line
        case .text: return .text
        case .pencil: return .pencil
        case .highlighter: return .highlighter
        case .counter: return .counter
        case .redact: return .redact
        case .spotlight: return .spotlight
        case .select, .crop: return nil
        }
    }
}

enum ArrowStyle: String, CaseIterable { case tapered, line, double, curved
    var title: String { ["tapered": "Arrow", "line": "Thin arrow", "double": "Double-headed", "curved": "Curved"][rawValue]! }
}
/// Text presets, like CleanShot's seven text styles.
enum TextStyle: String, CaseIterable { case outlined, plain, shadow, pill, bordered, highlight, typewriter
    var title: String {
        ["outlined": "Outlined", "plain": "Plain", "shadow": "Shadow", "pill": "Label",
         "bordered": "Box", "highlight": "Highlighted", "typewriter": "Typewriter"][rawValue]!
    }
    /// Styles drawn on a box get more padding around the text.
    var isBoxed: Bool { self == .pill || self == .bordered || self == .highlight || self == .typewriter }
}
enum RedactStyle: String, CaseIterable { case pixelate, blur, blackout
    var title: String { ["pixelate": "Pixelate", "blur": "Blur", "blackout": "Black out"][rawValue]! }
}

/// One drawn object. A value type, so undo is just keeping old arrays.
/// Coordinates are in image pixels (document space).
struct Annotation: Identifiable {
    enum Kind: String { case arrow, line, rectangle, filledRectangle, ellipse, pencil, highlighter, text, counter, redact, spotlight, image }

    let id: UUID
    var kind: Kind
    var color: NSColor
    var lineWidth: CGFloat
    /// Shapes: [start, end] (+ optional curve control point for arrows/lines).
    /// Freehand: the path. Text/counter/image: [origin] or [start, end].
    var points: [CGPoint]
    var text: String = ""
    var fontSize: CGFloat = 0
    var arrowStyle: ArrowStyle = .tapered
    var textStyle: TextStyle = .outlined
    var redactStyle: RedactStyle = .pixelate
    var counterStyle: CounterStyle = .numbers
    /// Redaction strength (block size, blur radius) or spotlight dimming, 0...1.
    var strength: CGFloat = 0.5
    var image: CGImage?
    /// Counter label, filled in at render time from document order.
    var counterLabel: String = ""

    init(kind: Kind, color: NSColor, lineWidth: CGFloat, points: [CGPoint], id: UUID = UUID()) {
        self.id = id
        self.kind = kind
        self.color = color
        self.lineWidth = lineWidth
        self.points = points
    }

    func copyWithNewID(offset: CGFloat) -> Annotation {
        var a = Annotation(kind: kind, color: color, lineWidth: lineWidth, points: points.map { CGPoint(x: $0.x + offset, y: $0.y + offset) })
        a.text = text; a.fontSize = fontSize; a.arrowStyle = arrowStyle; a.textStyle = textStyle
        a.redactStyle = redactStyle; a.image = image; a.counterStyle = counterStyle; a.strength = strength
        return a
    }

    var start: CGPoint { points.first ?? .zero }
    var end: CGPoint { points.count > 1 ? points[1] : start }
    /// The curve's control point: one the user dragged, or for the curved
    /// arrow style a gentle bend to the left of the direction of travel.
    var control: CGPoint? {
        guard kind == .arrow || kind == .line else { return nil }
        if points.count > 2 { return points[2] }
        if kind == .arrow && arrowStyle == .curved {
            let dx = end.x - start.x, dy = end.y - start.y
            let len = hypot(dx, dy)
            guard len > 1 else { return nil }
            let bend = len * 0.28
            return CGPoint(x: (start.x + end.x) / 2 + dy / len * bend, y: (start.y + end.y) / 2 - dx / len * bend)
        }
        return nil
    }

    var rect: CGRect {
        CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
    }

    var isRectBased: Bool { [.rectangle, .filledRectangle, .ellipse, .redact, .spotlight, .image].contains(kind) }
    var isLineBased: Bool { kind == .arrow || kind == .line }
    var isFreehand: Bool { kind == .pencil || kind == .highlighter }

    // MARK: Text & counter metrics

    var font: NSFont {
        textStyle == .typewriter ? NSFont.monospacedSystemFont(ofSize: fontSize, weight: .semibold)
                                 : NSFont.systemFont(ofSize: fontSize, weight: .bold)
    }

    /// The text's own color in this style.
    var textForeground: NSColor {
        switch textStyle {
        case .pill: return color.contrastingText
        case .highlight: return NSColor(white: 0.08, alpha: 1)
        default: return color
        }
    }

    var textAttributes: [NSAttributedString.Key: Any] {
        let para = NSMutableParagraphStyle()
        para.alignment = .left
        var attrs: [NSAttributedString.Key: Any] = [.font: font, .paragraphStyle: para]
        attrs[.foregroundColor] = textForeground
        return attrs
    }

    var textPadding: CGFloat { textStyle.isBoxed ? fontSize * 0.45 : fontSize * 0.12 }

    var textSize: CGSize {
        let s = (text.isEmpty ? " " : text) as NSString
        let r = s.boundingRect(with: CGSize(width: 100_000, height: 100_000), options: [.usesLineFragmentOrigin], attributes: textAttributes)
        return CGSize(width: ceil(r.width) + textPadding * 2, height: ceil(r.height) + textPadding * 2)
    }

    var counterRadius: CGFloat { max(lineWidth * 3.2, 12) }

    /// Bounds used for hit testing, selection and canvas growth.
    var bounds: CGRect {
        switch kind {
        case .text:
            return CGRect(origin: start, size: textSize)
        case .counter:
            let r = counterRadius
            return CGRect(x: start.x - r, y: start.y - r, width: r * 2, height: r * 2)
        case .pencil, .highlighter:
            guard let f = points.first else { return .zero }
            var minP = f, maxP = f
            for p in points { minP.x = min(minP.x, p.x); minP.y = min(minP.y, p.y); maxP.x = max(maxP.x, p.x); maxP.y = max(maxP.y, p.y) }
            return CGRect(x: minP.x, y: minP.y, width: maxP.x - minP.x, height: maxP.y - minP.y).insetBy(dx: -lineWidth, dy: -lineWidth)
        case .arrow, .line:
            var r = CGRect(x: min(start.x, end.x), y: min(start.y, end.y), width: abs(end.x - start.x), height: abs(end.y - start.y))
            if let c = control { r = r.union(CGRect(origin: c, size: .zero)) }
            let pad = kind == .arrow ? lineWidth * 3 : lineWidth
            return r.insetBy(dx: -pad, dy: -pad)
        default:
            return rect.insetBy(dx: -lineWidth / 2, dy: -lineWidth / 2)
        }
    }

    // MARK: Hit testing

    func hitTest(_ p: CGPoint, tolerance: CGFloat) -> Bool {
        switch kind {
        case .arrow, .line:
            let pts = curvePoints(segments: 24)
            return zip(pts, pts.dropFirst()).contains { Annotation.distance(p, $0, $1) <= max(lineWidth, tolerance) }
        case .pencil, .highlighter:
            if points.count == 1 { return hypot(p.x - start.x, p.y - start.y) <= lineWidth + tolerance }
            return zip(points, points.dropFirst()).contains { Annotation.distance(p, $0, $1) <= lineWidth / 2 + tolerance }
        case .rectangle, .ellipse:
            // Hollow shapes: the border, plus the inside for easy grabbing.
            return rect.insetBy(dx: -tolerance - lineWidth / 2, dy: -tolerance - lineWidth / 2).contains(p)
        case .counter:
            return hypot(p.x - start.x, p.y - start.y) <= counterRadius + tolerance
        default:
            return bounds.insetBy(dx: -tolerance, dy: -tolerance).contains(p)
        }
    }

    static func distance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let dx = b.x - a.x, dy = b.y - a.y
        let len2 = dx * dx + dy * dy
        guard len2 > 0 else { return hypot(p.x - a.x, p.y - a.y) }
        let t = max(0, min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2))
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// Points along the (possibly curved) arrow/line.
    func curvePoints(segments: Int) -> [CGPoint] {
        guard let c = control else { return [start, end] }
        return (0...segments).map { i in
            // Split into typed terms: the one-line form times out Swift 6.1's type checker.
            let t: CGFloat = CGFloat(i) / CGFloat(segments)
            let u: CGFloat = 1 - t
            let a: CGFloat = u * u, b: CGFloat = 2 * u * t, e: CGFloat = t * t
            let x: CGFloat = a * start.x + b * c.x + e * end.x
            let y: CGFloat = a * start.y + b * c.y + e * end.y
            return CGPoint(x: x, y: y)
        }
    }

    // MARK: Moving & resizing

    mutating func move(by d: CGPoint) {
        points = points.map { CGPoint(x: $0.x + d.x, y: $0.y + d.y) }
    }

    /// Handles the user can drag: corners for boxes, endpoints (and the
    /// curve point) for lines and arrows.
    var handles: [CGPoint] {
        if isRectBased {
            let r = rect
            return [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                    CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
        }
        if isLineBased {
            let mid = control.map { c in
                // The visual midpoint of a quadratic curve.
                CGPoint(x: 0.25 * start.x + 0.5 * c.x + 0.25 * end.x, y: 0.25 * start.y + 0.5 * c.y + 0.25 * end.y)
            } ?? CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
            return [start, end, mid]
        }
        return []
    }

    mutating func dragHandle(_ index: Int, to p: CGPoint, square: Bool) {
        if isRectBased {
            let r = rect
            // Opposite corner stays fixed.
            let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY),
                           CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            let fixed = corners[(index + 2) % 4]
            var q = p
            if kind == .image, let img = image {
                // Images keep their aspect ratio.
                let aspect = CGFloat(img.width) / CGFloat(img.height)
                let w = abs(q.x - fixed.x)
                q.y = fixed.y + (q.y >= fixed.y ? 1 : -1) * w / aspect
            } else if square {
                let side = max(abs(q.x - fixed.x), abs(q.y - fixed.y))
                q = CGPoint(x: fixed.x + (q.x >= fixed.x ? side : -side), y: fixed.y + (q.y >= fixed.y ? side : -side))
            }
            points = [fixed, q]
        } else if isLineBased {
            switch index {
            case 0: points[0] = square ? Annotation.snap45(from: end, to: p) : p
            case 1: points[1] = square ? Annotation.snap45(from: start, to: p) : p
            default:
                // Dragging the middle bends the arrow. Solve for the control
                // point that puts the curve's midpoint under the cursor.
                let c = CGPoint(x: 2 * p.x - 0.5 * (start.x + end.x), y: 2 * p.y - 0.5 * (start.y + end.y))
                if points.count > 2 { points[2] = c } else { points.append(c) }
                // Close to straight: drop the curve.
                let mid = CGPoint(x: (start.x + end.x) / 2, y: (start.y + end.y) / 2)
                if hypot(p.x - mid.x, p.y - mid.y) < 4 { points = [start, end] }
            }
        }
    }

    static func snap45(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let dx = b.x - a.x, dy = b.y - a.y
        let angle = atan2(dy, dx)
        let snapped = (angle / (.pi / 4)).rounded() * (.pi / 4)
        let len = hypot(dx, dy)
        return CGPoint(x: a.x + cos(snapped) * len, y: a.y + sin(snapped) * len)
    }
}

extension NSColor {
    /// Black or white, whichever reads better on this color.
    var contrastingText: NSColor {
        guard let c = usingColorSpace(.sRGB) else { return .white }
        let lum = 0.299 * c.redComponent + 0.587 * c.greenComponent + 0.114 * c.blueComponent
        return lum > 0.65 ? .black : .white
    }
}

/// Default palette shown in the editor.
enum Palette {
    static let colors: [NSColor] = [
        NSColor(srgbRed: 1.00, green: 0.23, blue: 0.19, alpha: 1), // red
        NSColor(srgbRed: 1.00, green: 0.58, blue: 0.00, alpha: 1), // orange
        NSColor(srgbRed: 1.00, green: 0.84, blue: 0.04, alpha: 1), // yellow
        NSColor(srgbRed: 0.20, green: 0.78, blue: 0.35, alpha: 1), // green
        NSColor(srgbRed: 0.04, green: 0.52, blue: 1.00, alpha: 1), // blue
        NSColor(srgbRed: 0.69, green: 0.32, blue: 0.87, alpha: 1), // purple
        NSColor(srgbRed: 1.00, green: 0.18, blue: 0.57, alpha: 1), // pink
        NSColor.black,
        NSColor.white,
    ]
    static let highlighter = NSColor(srgbRed: 1.0, green: 0.92, blue: 0.0, alpha: 1)
}
