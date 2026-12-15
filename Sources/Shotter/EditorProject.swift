import AppKit
import ShotterCore
import UniformTypeIdentifiers

/// A `.shotter` file: the original image plus every annotation and the
/// background, so an edit can be reopened and changed later (CleanShot's
/// project files). JSON with the images as base64 PNG.
struct EditorProject: Codable {
    static let fileExtension = "shotter"
    static let utType = UTType(exportedAs: "dev.shotter.project", conformingTo: .json)

    struct Rect: Codable { var x, y, w, h: Double }
    struct Point: Codable { var x, y: Double }

    struct Background: Codable {
        var fill: String          // none, gradient, solid, wallpaper, image
        var gradient: Int?
        var color: [Double]?
        var image: Data?
        var padding, cornerRadius, shadow: Double
        var aspect: String
        var alignment: String?

        init(_ b: BackgroundSettings) {
            fill = "none"
            padding = b.padding; cornerRadius = b.cornerRadius; shadow = b.shadow
            aspect = b.aspect.rawValue
            alignment = b.alignment.rawValue
            switch b.fill {
            case .none: break
            case .gradient(let i): fill = "gradient"; gradient = i
            case .solid(let c): fill = "solid"; color = EditorProject.rgba(c)
            case .wallpaper: fill = "wallpaper"
            case .image(let img): fill = "image"; image = EditorProject.jpegOrPNG(img)
            }
        }

        var settings: BackgroundSettings {
            var b = BackgroundSettings()
            switch fill {
            case "gradient": b.fill = .gradient(gradient ?? 0)
            case "solid": b.fill = .solid(EditorProject.color(color ?? [1, 1, 1, 1]))
            case "wallpaper": b.fill = .wallpaper
            case "image": b.fill = image.flatMap(EditorProject.image).map { .image($0) } ?? .none
            default: b.fill = .none
            }
            b.padding = padding
            b.cornerRadius = cornerRadius
            b.shadow = shadow
            b.aspect = BackgroundSettings.Aspect(rawValue: aspect) ?? .auto
            b.alignment = alignment.flatMap(BackgroundSettings.Alignment.init(rawValue:)) ?? .center
            return b
        }
    }

    struct Item: Codable {
        var id: UUID
        var kind: String
        var color: [Double]
        var lineWidth: Double
        var points: [Point]
        var text: String
        var fontSize: Double
        var arrowStyle: String
        var textStyle: String
        var redactStyle: String
        var counterStyle: String
        var strength: Double
        var image: Data?
    }

    var format = 1
    var app = "Shotter"
    var scale: Double
    var base: Data
    var canvas: Rect
    var counterStart: Int
    var background: Background
    var annotations: [Item]

    // MARK: State ⇄ project

    init?(state: EditorState, scale: CGFloat) {
        guard let base = EditorProject.png(state.base) else { return nil }
        self.scale = Double(scale)
        self.base = base
        canvas = Rect(x: state.canvas.minX, y: state.canvas.minY, w: state.canvas.width, h: state.canvas.height)
        counterStart = state.counterStart
        background = Background(state.background)
        annotations = state.annotations.map { a in
            Item(id: a.id, kind: a.kind.rawValue, color: EditorProject.rgba(a.color), lineWidth: a.lineWidth,
                 points: a.points.map { Point(x: $0.x, y: $0.y) }, text: a.text, fontSize: a.fontSize,
                 arrowStyle: a.arrowStyle.rawValue, textStyle: a.textStyle.rawValue, redactStyle: a.redactStyle.rawValue,
                 counterStyle: a.counterStyle.rawValue, strength: a.strength, image: a.image.flatMap(EditorProject.png))
        }
    }

    func state() -> EditorState? {
        guard let base = EditorProject.image(base) else { return nil }
        var s = EditorState(base: base, canvas: CGRect(x: canvas.x, y: canvas.y, width: canvas.w, height: canvas.h))
        s.counterStart = counterStart
        s.background = background.settings
        s.annotations = annotations.compactMap { i in
            guard let kind = Annotation.Kind(rawValue: i.kind) else { return nil }
            var a = Annotation(kind: kind, color: EditorProject.color(i.color), lineWidth: i.lineWidth,
                               points: i.points.map { CGPoint(x: $0.x, y: $0.y) }, id: i.id)
            a.text = i.text
            a.fontSize = i.fontSize
            a.arrowStyle = ArrowStyle(rawValue: i.arrowStyle) ?? .tapered
            a.textStyle = TextStyle(rawValue: i.textStyle) ?? .outlined
            a.redactStyle = RedactStyle(rawValue: i.redactStyle) ?? .pixelate
            a.counterStyle = CounterStyle(rawValue: i.counterStyle) ?? .numbers
            a.strength = i.strength
            a.image = i.image.flatMap(EditorProject.image)
            return a
        }
        return s
    }

    // MARK: Files

    func write(to url: URL) throws {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        try enc.encode(self).write(to: url, options: .atomic)
    }

    static func read(from url: URL) throws -> EditorProject {
        try JSONDecoder().decode(EditorProject.self, from: Data(contentsOf: url))
    }

    static func isProject(_ url: URL) -> Bool { url.pathExtension.lowercased() == fileExtension }

    // MARK: Helpers

    static func png(_ img: CGImage) -> Data? {
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, nil)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    /// Photos as JPEG (much smaller), anything with transparency as PNG.
    static func jpegOrPNG(_ img: CGImage) -> Data? {
        guard !img.hasAlpha else { return png(img) }
        let data = NSMutableData()
        guard let dest = CGImageDestinationCreateWithData(data, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(dest, img, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(dest) ? data as Data : nil
    }

    static func image(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    static func rgba(_ c: NSColor) -> [Double] {
        let s = c.usingColorSpace(.sRGB) ?? .black
        return [s.redComponent, s.greenComponent, s.blueComponent, s.alphaComponent].map(Double.init)
    }

    static func color(_ v: [Double]) -> NSColor {
        let x = v + Array(repeating: 1, count: max(0, 4 - v.count))
        return NSColor(srgbRed: x[0], green: x[1], blue: x[2], alpha: x[3])
    }
}
