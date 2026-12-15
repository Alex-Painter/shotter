import AppKit
import CoreImage
import ShotterCore

/// Background ("beautify") settings applied around the screenshot on export.
struct BackgroundSettings: Equatable {
    enum Fill: Equatable {
        case none
        case gradient(Int)   // index into BackgroundSettings.gradients
        case solid(NSColor)
        case wallpaper
        case image(CGImage)
    }
    /// Where the screenshot sits when the background is larger than
    /// padding requires (a fixed aspect ratio).
    enum Alignment: String, CaseIterable {
        case topLeft, top, topRight, left, center, right, bottomLeft, bottom, bottomRight
        var x: CGFloat { [.topLeft, .left, .bottomLeft].contains(self) ? 0 : [.topRight, .right, .bottomRight].contains(self) ? 1 : 0.5 }
        var y: CGFloat { [.topLeft, .top, .topRight].contains(self) ? 0 : [.bottomLeft, .bottom, .bottomRight].contains(self) ? 1 : 0.5 }
        var symbol: String {
            switch self {
            case .topLeft: return "arrow.up.left"
            case .top: return "arrow.up"
            case .topRight: return "arrow.up.right"
            case .left: return "arrow.left"
            case .center: return "circle.fill"
            case .right: return "arrow.right"
            case .bottomLeft: return "arrow.down.left"
            case .bottom: return "arrow.down"
            case .bottomRight: return "arrow.down.right"
            }
        }
    }
    enum Aspect: String, CaseIterable {
        case auto, r16x9 = "16:9", r4x3 = "4:3", r1x1 = "1:1", r9x16 = "9:16"
        var ratio: CGFloat? {
            switch self { case .auto: return nil; case .r16x9: return 16/9; case .r4x3: return 4/3; case .r1x1: return 1; case .r9x16: return 9/16 }
        }
    }

    var fill: Fill = .none
    /// In points; multiplied by the image scale.
    var padding: CGFloat = 64
    var cornerRadius: CGFloat = 12
    var shadow: CGFloat = 0.5
    var aspect: Aspect = .auto
    var alignment: Alignment = .center

    var enabled: Bool { fill != .none }

    static let gradients: [(String, NSColor, NSColor)] = [
        ("Lagoon", NSColor(srgbRed: 0.27, green: 0.85, blue: 0.82, alpha: 1), NSColor(srgbRed: 0.33, green: 0.38, blue: 0.93, alpha: 1)),
        ("Sunset", NSColor(srgbRed: 1.00, green: 0.62, blue: 0.40, alpha: 1), NSColor(srgbRed: 0.93, green: 0.24, blue: 0.47, alpha: 1)),
        ("Mint", NSColor(srgbRed: 0.66, green: 0.93, blue: 0.70, alpha: 1), NSColor(srgbRed: 0.18, green: 0.64, blue: 0.56, alpha: 1)),
        ("Grape", NSColor(srgbRed: 0.75, green: 0.52, blue: 0.99, alpha: 1), NSColor(srgbRed: 0.36, green: 0.20, blue: 0.80, alpha: 1)),
        ("Peach", NSColor(srgbRed: 1.00, green: 0.85, blue: 0.70, alpha: 1), NSColor(srgbRed: 0.98, green: 0.56, blue: 0.55, alpha: 1)),
        ("Ocean", NSColor(srgbRed: 0.18, green: 0.55, blue: 0.98, alpha: 1), NSColor(srgbRed: 0.06, green: 0.17, blue: 0.45, alpha: 1)),
        ("Graphite", NSColor(srgbRed: 0.36, green: 0.38, blue: 0.42, alpha: 1), NSColor(srgbRed: 0.10, green: 0.11, blue: 0.13, alpha: 1)),
        ("Lemon", NSColor(srgbRed: 1.00, green: 0.94, blue: 0.45, alpha: 1), NSColor(srgbRed: 0.98, green: 0.69, blue: 0.20, alpha: 1)),
        ("Aurora", NSColor(srgbRed: 0.31, green: 0.98, blue: 0.70, alpha: 1), NSColor(srgbRed: 0.24, green: 0.36, blue: 0.95, alpha: 1)),
        ("Rose", NSColor(srgbRed: 1.00, green: 0.75, blue: 0.80, alpha: 1), NSColor(srgbRed: 0.80, green: 0.36, blue: 0.62, alpha: 1)),
        ("Dusk", NSColor(srgbRed: 0.98, green: 0.45, blue: 0.35, alpha: 1), NSColor(srgbRed: 0.30, green: 0.20, blue: 0.55, alpha: 1)),
        ("Sky", NSColor(srgbRed: 0.65, green: 0.88, blue: 1.00, alpha: 1), NSColor(srgbRed: 0.36, green: 0.62, blue: 0.95, alpha: 1)),
        ("Forest", NSColor(srgbRed: 0.42, green: 0.75, blue: 0.45, alpha: 1), NSColor(srgbRed: 0.08, green: 0.32, blue: 0.27, alpha: 1)),
        ("Ember", NSColor(srgbRed: 0.99, green: 0.80, blue: 0.30, alpha: 1), NSColor(srgbRed: 0.85, green: 0.20, blue: 0.15, alpha: 1)),
        ("Lavender", NSColor(srgbRed: 0.90, green: 0.85, blue: 1.00, alpha: 1), NSColor(srgbRed: 0.62, green: 0.56, blue: 0.95, alpha: 1)),
        ("Midnight", NSColor(srgbRed: 0.20, green: 0.24, blue: 0.45, alpha: 1), NSColor(srgbRed: 0.03, green: 0.04, blue: 0.12, alpha: 1)),
    ]
    static let solids: [NSColor] = [.white, NSColor(white: 0.93, alpha: 1), NSColor(white: 0.12, alpha: 1), .black]
}

/// Everything the editor knows about one image. A struct so whole states
/// can be pushed onto the undo stack.
struct EditorState {
    var base: CGImage
    var annotations: [Annotation] = []
    /// The visible canvas in document (pixel) space. Starts as the image
    /// bounds; crop shrinks it, drawing past the edge grows it.
    var canvas: CGRect
    var background = BackgroundSettings()
    /// The first counter's number (CleanShot lets you start anywhere).
    var counterStart = 1
}

/// Renders an EditorState. Shared by the on-screen canvas and export, so
/// what you see is exactly what gets copied or saved.
final class Renderer {
    let scale: CGFloat
    private var pixelCache: [UUID: (rect: CGRect, key: String, image: CGImage)] = [:]
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])
    private var wallpaper: CGImage?

    init(scale: CGFloat) { self.scale = scale }

    /// Size of the exported image and where the canvas sits inside it.
    func layout(_ s: EditorState) -> (size: CGSize, canvasOrigin: CGPoint) {
        guard s.background.enabled else { return (s.canvas.size, .zero) }
        let pad = s.background.padding * scale
        var w = s.canvas.width + pad * 2, h = s.canvas.height + pad * 2
        if let ratio = s.background.aspect.ratio {
            if w / h < ratio { w = h * ratio } else { h = w / ratio }
        }
        let al = s.background.alignment
        return (CGSize(width: w.rounded(), height: h.rounded()),
                CGPoint(x: (pad + (w - pad * 2 - s.canvas.width) * al.x).rounded(),
                        y: (pad + (h - pad * 2 - s.canvas.height) * al.y).rounded()))
    }

    /// Draw into a top-left-origin context whose units are output pixels.
    /// `hidden` skips an annotation (the one being text-edited).
    func draw(_ s: EditorState, in ctx: CGContext, hidden: UUID? = nil) {
        let (size, origin) = layout(s)
        let outRect = CGRect(origin: .zero, size: size)
        let canvasOut = CGRect(origin: origin, size: s.canvas.size)

        if s.background.enabled {
            drawBackground(s.background, in: ctx, rect: outRect)
        }

        ctx.saveGState()
        if s.background.enabled && s.background.shadow > 0 {
            // The shadow follows the content's alpha (so transparent window
            // corners stay transparent), via a transparency layer.
            ctx.setShadow(offset: CGSize(width: 0, height: 10 * scale * s.background.shadow), blur: 40 * scale * s.background.shadow,
                          color: NSColor.black.withAlphaComponent(0.35 + 0.25 * s.background.shadow).cgColor)
        }
        ctx.beginTransparencyLayer(auxiliaryInfo: nil)
        if s.background.enabled && s.background.cornerRadius > 0 {
            let r = s.background.cornerRadius * scale
            ctx.addPath(CGPath(roundedRect: canvasOut, cornerWidth: r, cornerHeight: r, transform: nil))
            ctx.clip()
        } else {
            ctx.clip(to: canvasOut)
        }
        // Document space → output space.
        ctx.translateBy(x: origin.x - s.canvas.minX, y: origin.y - s.canvas.minY)
        drawContent(s, in: ctx, hidden: hidden)
        ctx.endTransparencyLayer()
        ctx.restoreGState()
    }

    /// Base image and annotations in document space.
    func drawContent(_ s: EditorState, in ctx: CGContext, hidden: UUID?) {
        // Areas outside the image (a grown canvas) stay transparent.
        let baseRect = CGRect(x: 0, y: 0, width: s.base.width, height: s.base.height)
        Renderer.drawImage(s.base, in: ctx, rect: baseRect)

        let annotations = numberedCounters(s.annotations, start: s.counterStart)
        // Layers: pasted images and redactions sit on the picture,
        // then the spotlight dims it, then marks go on top.
        for a in annotations where a.kind == .image && a.id != hidden { drawAnnotation(a, base: s.base, in: ctx) }
        for a in annotations where a.kind == .redact && a.id != hidden { drawAnnotation(a, base: s.base, in: ctx) }
        let spots = annotations.filter { $0.kind == .spotlight }
        if !spots.isEmpty {
            ctx.saveGState()
            let path = CGMutablePath()
            path.addRect(s.canvas.insetBy(dx: -1, dy: -1))
            for sp in spots { path.addRoundedRect(in: sp.rect, cornerWidth: 6 * scale, cornerHeight: 6 * scale) }
            ctx.addPath(path)
            let dim = 0.2 + 0.7 * (spots.map(\.strength).max() ?? 0.5)
            ctx.setFillColor(NSColor.black.withAlphaComponent(dim).cgColor)
            ctx.fillPath(using: .evenOdd)
            ctx.restoreGState()
        }
        for a in annotations where ![.image, .redact, .spotlight].contains(a.kind) && a.id != hidden {
            drawAnnotation(a, base: s.base, in: ctx)
        }
    }

    /// Counters number themselves in drawing order, each style on its own
    /// sequence (1, 2, 3 and A, B, C can live side by side).
    func numberedCounters(_ list: [Annotation], start: Int = 1) -> [Annotation] {
        var next: [CounterStyle: Int] = [:]
        return list.map { a in
            var a = a
            if a.kind == .counter {
                let n = next[a.counterStyle, default: 0]
                a.counterLabel = a.counterStyle.label(index: n, start: max(1, start))
                next[a.counterStyle] = n + 1
            }
            return a
        }
    }

    // MARK: Annotations

    func drawAnnotation(_ a: Annotation, base: CGImage, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setLineCap(.round)
        ctx.setLineJoin(.round)
        let shadow = { ctx.setShadow(offset: CGSize(width: 0, height: 1 * self.scale), blur: 3 * self.scale,
                                     color: NSColor.black.withAlphaComponent(0.35).cgColor) }

        switch a.kind {
        case .arrow:
            shadow()
            drawArrow(a, in: ctx)
        case .line:
            shadow()
            ctx.setStrokeColor(a.color.cgColor)
            ctx.setLineWidth(a.lineWidth)
            ctx.addPath(curvePath(a))
            ctx.strokePath()
        case .rectangle:
            shadow()
            ctx.setStrokeColor(a.color.cgColor)
            ctx.setLineWidth(a.lineWidth)
            let r = a.rect
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(a.lineWidth, r.width / 2), cornerHeight: min(a.lineWidth, r.height / 2), transform: nil))
            ctx.strokePath()
        case .filledRectangle:
            ctx.setFillColor(a.color.cgColor)
            let r = a.rect
            ctx.addPath(CGPath(roundedRect: r, cornerWidth: min(4 * scale, r.width / 2), cornerHeight: min(4 * scale, r.height / 2), transform: nil))
            ctx.fillPath()
        case .ellipse:
            shadow()
            ctx.setStrokeColor(a.color.cgColor)
            ctx.setLineWidth(a.lineWidth)
            ctx.strokeEllipse(in: a.rect)
        case .pencil:
            shadow()
            ctx.setStrokeColor(a.color.cgColor)
            ctx.setLineWidth(a.lineWidth)
            ctx.addPath(Renderer.smoothPath(a.points))
            ctx.strokePath()
        case .highlighter:
            ctx.setBlendMode(.multiply)
            ctx.setStrokeColor(a.color.withAlphaComponent(0.5).cgColor)
            ctx.setLineWidth(a.lineWidth)
            // Straight bars (snapped to text, or Shift) end flush.
            ctx.setLineCap(a.points.count == 2 ? .butt : .square)
            ctx.addPath(Renderer.smoothPath(a.points))
            ctx.strokePath()
        case .text:
            drawText(a, in: ctx)
        case .counter:
            drawCounter(a, in: ctx)
        case .redact:
            drawRedaction(a, base: base, in: ctx)
        case .image:
            if let img = a.image {
                ctx.setShadow(offset: CGSize(width: 0, height: 2 * scale), blur: 10 * scale, color: NSColor.black.withAlphaComponent(0.3).cgColor)
                Renderer.drawImage(img, in: ctx, rect: a.rect)
            }
        case .spotlight:
            break // drawn as a group
        }
    }

    private func curvePath(_ a: Annotation) -> CGPath {
        let p = CGMutablePath()
        p.move(to: a.start)
        if let c = a.control { p.addQuadCurve(to: a.end, control: c) } else { p.addLine(to: a.end) }
        return p
    }

    private func drawArrow(_ a: Annotation, in ctx: CGContext) {
        let w = a.lineWidth
        // Direction of the tip: along the curve's last tangent.
        let tipFrom = a.control ?? a.start
        let angle = atan2(a.end.y - tipFrom.y, a.end.x - tipFrom.x)
        let length = hypot(a.end.x - a.start.x, a.end.y - a.start.y)
        let headLen = min(max(w * 4.2, 14 * scale), length * 0.6)
        let headHalf = headLen * 0.62

        func head(at tip: CGPoint, angle: CGFloat) -> CGPath {
            let base = CGPoint(x: tip.x - cos(angle) * headLen, y: tip.y - sin(angle) * headLen)
            let nx = -sin(angle), ny = cos(angle)
            let p = CGMutablePath()
            p.move(to: tip)
            p.addLine(to: CGPoint(x: base.x + nx * headHalf, y: base.y + ny * headHalf))
            // A slight notch makes the head look less blunt.
            p.addLine(to: CGPoint(x: tip.x - cos(angle) * headLen * 0.78, y: tip.y - sin(angle) * headLen * 0.78))
            p.addLine(to: CGPoint(x: base.x - nx * headHalf, y: base.y - ny * headHalf))
            p.closeSubpath()
            return p
        }

        ctx.setFillColor(a.color.cgColor)
        ctx.setStrokeColor(a.color.cgColor)
        switch a.arrowStyle {
        case .tapered, .curved:
            if a.control == nil {
                // Shaft that widens from a point at the tail to full width at the head.
                let shaftEnd = CGPoint(x: a.end.x - cos(angle) * headLen * 0.7, y: a.end.y - sin(angle) * headLen * 0.7)
                let nx = -sin(angle), ny = cos(angle)
                let tailW = w * 0.25, headW = w * 0.75
                let p = CGMutablePath()
                p.move(to: CGPoint(x: a.start.x + nx * tailW, y: a.start.y + ny * tailW))
                p.addLine(to: CGPoint(x: shaftEnd.x + nx * headW, y: shaftEnd.y + ny * headW))
                p.addLine(to: CGPoint(x: shaftEnd.x - nx * headW, y: shaftEnd.y - ny * headW))
                p.addLine(to: CGPoint(x: a.start.x - nx * tailW, y: a.start.y - ny * tailW))
                p.closeSubpath()
                ctx.addPath(p)
                ctx.fillPath()
                ctx.addArc(center: a.start, radius: tailW, startAngle: 0, endAngle: .pi * 2, clockwise: false)
                ctx.fillPath()
            } else {
                ctx.setLineWidth(w)
                ctx.addPath(shortenedCurve(a, by: headLen * 0.7))
                ctx.strokePath()
            }
            ctx.addPath(head(at: a.end, angle: angle))
            ctx.fillPath()
        case .line, .double:
            let lw = max(2 * scale, w * 0.55)
            ctx.setLineWidth(lw)
            ctx.addPath(curvePath(a))
            ctx.strokePath()
            func openHead(_ tip: CGPoint, _ ang: CGFloat) {
                let l = headLen * 0.8, spread: CGFloat = .pi / 6.5
                ctx.move(to: CGPoint(x: tip.x - cos(ang - spread) * l, y: tip.y - sin(ang - spread) * l))
                ctx.addLine(to: tip)
                ctx.addLine(to: CGPoint(x: tip.x - cos(ang + spread) * l, y: tip.y - sin(ang + spread) * l))
                ctx.strokePath()
            }
            openHead(a.end, angle)
            if a.arrowStyle == .double {
                let fromEnd = a.control ?? a.end
                openHead(a.start, atan2(a.start.y - fromEnd.y, a.start.x - fromEnd.x))
            }
        }
    }

    private func shortenedCurve(_ a: Annotation, by amount: CGFloat) -> CGPath {
        let pts = a.curvePoints(segments: 40)
        let p = CGMutablePath()
        guard pts.count > 1 else { return p }
        var remaining = amount
        var trimmed = pts
        while trimmed.count > 2 {
            let last = trimmed[trimmed.count - 1], prev = trimmed[trimmed.count - 2]
            let seg = hypot(last.x - prev.x, last.y - prev.y)
            if seg >= remaining {
                let t = (seg - remaining) / seg
                trimmed[trimmed.count - 1] = CGPoint(x: prev.x + (last.x - prev.x) * t, y: prev.y + (last.y - prev.y) * t)
                break
            }
            remaining -= seg
            trimmed.removeLast()
        }
        p.addLines(between: trimmed)
        return p
    }

    private func drawText(_ a: Annotation, in ctx: CGContext) {
        let size = a.textSize
        let box = CGRect(origin: a.start, size: size)
        let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        let textRect = box.insetBy(dx: a.textPadding, dy: a.textPadding)
        let radius = a.fontSize * 0.35
        switch a.textStyle {
        case .pill:
            a.color.setFill()
            NSBezierPath(roundedRect: box, xRadius: radius, yRadius: radius).fill()
            (a.text as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin], attributes: a.textAttributes)
        case .bordered:
            let path = NSBezierPath(roundedRect: box.insetBy(dx: a.fontSize * 0.06, dy: a.fontSize * 0.06), xRadius: radius, yRadius: radius)
            (a.color.contrastingText == .white ? NSColor.white : NSColor(white: 0.1, alpha: 1)).withAlphaComponent(0.92).setFill()
            path.fill()
            path.lineWidth = max(2 * scale, a.fontSize * 0.1)
            a.color.setStroke()
            path.stroke()
            (a.text as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin], attributes: a.textAttributes)
        case .highlight:
            a.color.withAlphaComponent(0.55).setFill()
            NSBezierPath(roundedRect: box, xRadius: radius * 0.4, yRadius: radius * 0.4).fill()
            (a.text as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin], attributes: a.textAttributes)
        case .typewriter:
            NSColor(white: 0.98, alpha: 1).setFill()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.3)
            shadow.shadowBlurRadius = 4 * scale
            shadow.shadowOffset = NSSize(width: 0, height: -1 * scale)
            NSGraphicsContext.saveGraphicsState()
            shadow.set()
            NSBezierPath(roundedRect: box, xRadius: radius * 0.3, yRadius: radius * 0.3).fill()
            NSGraphicsContext.restoreGraphicsState()
            (a.text as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin], attributes: a.textAttributes)
        case .shadow:
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.75)
            shadow.shadowBlurRadius = a.fontSize * 0.25
            shadow.shadowOffset = NSSize(width: 0, height: -a.fontSize * 0.06)
            var attrs = a.textAttributes
            attrs[.shadow] = shadow
            (a.text as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin], attributes: attrs)
        case .outlined:
            // A contrasting outline keeps text readable on any background.
            var stroke = a.textAttributes
            stroke[.strokeColor] = a.color.contrastingText == .white ? NSColor.white : NSColor.black.withAlphaComponent(0.85)
            stroke[.strokeWidth] = 14.0 // percent of font size, positive = stroke only
            stroke[.foregroundColor] = NSColor.clear
            (a.text as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin], attributes: stroke)
            (a.text as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin], attributes: a.textAttributes)
        case .plain:
            (a.text as NSString).draw(with: textRect, options: [.usesLineFragmentOrigin], attributes: a.textAttributes)
        }
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawCounter(_ a: Annotation, in ctx: CGContext) {
        let r = a.counterRadius
        let circle = CGRect(x: a.start.x - r, y: a.start.y - r, width: r * 2, height: r * 2)
        ctx.setShadow(offset: CGSize(width: 0, height: 1 * scale), blur: 4 * scale, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        ctx.setFillColor(a.color.cgColor)
        ctx.fillEllipse(in: circle)
        ctx.setShadow(offset: .zero, blur: 0, color: nil)
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(max(1.5 * scale, r * 0.1))
        ctx.strokeEllipse(in: circle.insetBy(dx: r * 0.05, dy: r * 0.05))

        let ns = NSGraphicsContext(cgContext: ctx, flipped: true)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = ns
        let label = a.counterLabel as NSString
        let font = NSFont.systemFont(ofSize: r * (label.length > 2 ? 0.8 : 1.05), weight: .bold)
        let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: a.color.contrastingText]
        let sz = label.size(withAttributes: attrs)
        label.draw(at: CGPoint(x: a.start.x - sz.width / 2, y: a.start.y - sz.height / 2), withAttributes: attrs)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawRedaction(_ a: Annotation, base: CGImage, in ctx: CGContext) {
        let r = a.rect.integral
        guard r.width >= 1, r.height >= 1 else { return }
        switch a.redactStyle {
        case .blackout:
            ctx.setFillColor(NSColor.black.cgColor)
            ctx.fill(r)
        case .pixelate, .blur:
            let key = "\(a.redactStyle)\(a.strength)\(ObjectIdentifier(base))"
            if let cached = pixelCache[a.id], cached.rect == r, cached.key == key {
                Renderer.drawImage(cached.image, in: ctx, rect: r)
                return
            }
            let img = a.redactStyle == .pixelate ? pixelate(base, rect: r, seed: a.id, strength: a.strength)
                                                 : blur(base, rect: r, strength: a.strength)
            if let img {
                pixelCache[a.id] = (r, key, img)
                Renderer.drawImage(img, in: ctx, rect: r)
            } else {
                ctx.setFillColor(NSColor.black.cgColor)
                ctx.fill(r)
            }
        }
    }

    /// Pixelate with random noise per block, so the original can't be
    /// recovered by re-pixelating guesses (a known attack on plain mosaics).
    private func pixelate(_ base: CGImage, rect r: CGRect, seed: UUID, strength: CGFloat) -> CGImage? {
        let block = max(4, ((4 + 18 * strength) * scale).rounded())
        let bw = max(1, Int((r.width / block).rounded(.up))), bh = max(1, Int((r.height / block).rounded(.up)))
        guard let small = CGContext(data: nil, width: bw, height: bh, bitsPerComponent: 8, bytesPerRow: bw * 4,
                                    space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        small.interpolationQuality = .medium
        // Draw the region (outside the image counts as neutral gray).
        small.setFillColor(NSColor.gray.cgColor)
        small.fill(CGRect(x: 0, y: 0, width: bw, height: bh))
        let sx = CGFloat(bw) / r.width, sy = CGFloat(bh) / r.height
        // Base drawn in a bottom-left context: flip so rows line up.
        small.saveGState()
        small.translateBy(x: 0, y: CGFloat(bh))
        small.scaleBy(x: sx, y: -sy)
        small.translateBy(x: -r.minX, y: -r.minY)
        Renderer.drawImage(base, in: small, rect: CGRect(x: 0, y: 0, width: base.width, height: base.height))
        small.restoreGState()

        guard let data = small.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        var rng = SeededRandom(seed: seed)
        for i in 0..<(bw * bh) {
            let jitter = Int(rng.next() % 49) - 24
            for c in 0..<3 {
                let v = Int(data[i * 4 + c]) + jitter + Int(rng.next() % 9) - 4
                data[i * 4 + c] = UInt8(max(0, min(255, v)))
            }
        }
        return small.makeImage()
    }

    private func blur(_ base: CGImage, rect r: CGRect, strength: CGFloat) -> CGImage? {
        // Crop with a margin so the blur doesn't pull in transparent edges.
        let margin = 30 * scale
        let src = r.insetBy(dx: -margin, dy: -margin).intersection(CGRect(x: 0, y: 0, width: base.width, height: base.height))
        guard !src.isEmpty, let crop = base.cropping(to: src) else { return nil }
        let ci = CIImage(cgImage: crop).clampedToExtent()
        let f = CIFilter(name: "CIGaussianBlur")!
        f.setValue(ci, forKey: kCIInputImageKey)
        f.setValue((4 + 24 * strength) * scale, forKey: kCIInputRadiusKey)
        guard let out = f.outputImage else { return nil }
        // CI is bottom-left: the doc rect inside the crop, flipped.
        let local = CGRect(x: r.minX - src.minX, y: src.maxY - r.maxY, width: r.width, height: r.height)
        return ciContext.createCGImage(out, from: local)
    }

    // MARK: Background

    private func drawBackground(_ b: BackgroundSettings, in ctx: CGContext, rect: CGRect) {
        switch b.fill {
        case .none: break
        case .solid(let c):
            ctx.setFillColor(c.cgColor)
            ctx.fill(rect)
        case .gradient(let i):
            let g = BackgroundSettings.gradients[i % BackgroundSettings.gradients.count]
            if let grad = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: [g.1.cgColor, g.2.cgColor] as CFArray, locations: [0, 1]) {
                // A linear gradient paints the whole clip area: keep it to the background.
                ctx.saveGState()
                ctx.clip(to: rect)
                ctx.drawLinearGradient(grad, start: CGPoint(x: rect.minX, y: rect.minY), end: CGPoint(x: rect.maxX, y: rect.maxY),
                                       options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                ctx.restoreGState()
            }
        case .image(let img):
            let k = max(rect.width / CGFloat(img.width), rect.height / CGFloat(img.height))
            let w = CGFloat(img.width) * k, h = CGFloat(img.height) * k
            ctx.saveGState()
            ctx.clip(to: rect)
            Renderer.drawImage(img, in: ctx, rect: CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
            ctx.restoreGState()
        case .wallpaper:
            if wallpaper == nil, let screen = NSScreen.main, let url = NSWorkspace.shared.desktopImageURL(for: screen),
               let src = CGImageSourceCreateWithURL(url as CFURL, nil) {
                let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 3000]
                wallpaper = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary)
            }
            if let wp = wallpaper {
                // Aspect fill.
                let k = max(rect.width / CGFloat(wp.width), rect.height / CGFloat(wp.height))
                let w = CGFloat(wp.width) * k, h = CGFloat(wp.height) * k
                ctx.saveGState()
                ctx.clip(to: rect)
                Renderer.drawImage(wp, in: ctx, rect: CGRect(x: rect.midX - w / 2, y: rect.midY - h / 2, width: w, height: h))
                ctx.restoreGState()
            } else {
                ctx.setFillColor(NSColor.systemBlue.cgColor)
                ctx.fill(rect)
            }
        }
    }

    // MARK: Export

    /// The final bitmap: what Copy, Save and drag-out produce.
    func export(_ s: EditorState) -> CGImage? {
        let (size, _) = layout(s)
        let w = Int(size.width), h = Int(size.height)
        guard w > 0, h > 0,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: s.base.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
              ?? CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                           space: CGColorSpace(name: CGColorSpace.sRGB)!,
                           bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        // Make it top-left origin like the view.
        ctx.translateBy(x: 0, y: CGFloat(h))
        ctx.scaleBy(x: 1, y: -1)
        draw(s, in: ctx)
        return ctx.makeImage()
    }

    func invalidate(_ id: UUID) { pixelCache[id] = nil }

    // MARK: Helpers

    /// Draw a CGImage right side up in a top-left-origin context.
    static func drawImage(_ img: CGImage, in ctx: CGContext, rect: CGRect) {
        ctx.saveGState()
        ctx.translateBy(x: rect.minX, y: rect.maxY)
        ctx.scaleBy(x: 1, y: -1)
        ctx.draw(img, in: CGRect(origin: .zero, size: rect.size))
        ctx.restoreGState()
    }

    /// Catmull-Rom spline through the points, so pencil strokes look smooth.
    static func smoothPath(_ pts: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = pts.first else { return path }
        path.move(to: first)
        if pts.count == 1 { path.addLine(to: first); return path }
        if pts.count == 2 { path.addLine(to: pts[1]); return path }
        for i in 0..<(pts.count - 1) {
            let p0 = pts[max(0, i - 1)], p1 = pts[i], p2 = pts[i + 1], p3 = pts[min(pts.count - 1, i + 2)]
            let c1 = CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6)
            let c2 = CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            path.addCurve(to: p2, control1: c1, control2: c2)
        }
        return path
    }
}

/// Deterministic RNG (SplitMix64) so a redaction's noise doesn't change
/// every time it's redrawn.
struct SeededRandom {
    private var state: UInt64
    init(seed: UUID) {
        let u = seed.uuid
        state = UInt64(u.0) | UInt64(u.1) << 8 | UInt64(u.2) << 16 | UInt64(u.3) << 24 |
                UInt64(u.4) << 32 | UInt64(u.5) << 40 | UInt64(u.6) << 48 | UInt64(u.7) << 56
    }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
}
