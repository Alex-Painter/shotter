import AppKit
import ImageIO
import UniformTypeIdentifiers
import ShotterCore

enum CaptureKind: String {
    case area, window, fullscreen, previous, scrolling, annotated, opened, recording
    var title: String {
        switch self {
        case .area: return "Area"
        case .window: return "Window"
        case .fullscreen: return "Fullscreen"
        case .previous: return "Area"
        case .scrolling: return "Scrolling"
        case .annotated: return "Annotated"
        case .opened: return "Image"
        case .recording: return "Recording"
        }
    }
}

struct RecordingInfo {
    let format: RecordingFormat
    let duration: Double
    let pixelSize: CGSize
}

/// One screenshot as it moves through the app: overlay, editor, pin, file.
final class Capture {
    var image: CGImage
    /// Pixels per point. 2 on Retina, so the image shows at its real size.
    var scale: CGFloat
    let kind: CaptureKind
    let date = Date()
    /// Where the user saved it, if they did.
    var savedURL: URL?
    /// Set for screen recordings. `image` is then only the first frame, and
    /// the recording itself is the file at `savedURL`.
    private(set) var recording: RecordingInfo?
    /// The screen area it came from, in global top-left points, for area
    /// captures. A pin opens right there, over what was captured.
    var screenRect: CGRect?
    private var tempURL: URL?

    init(image: CGImage, scale: CGFloat, kind: CaptureKind) {
        self.image = image
        self.scale = max(1, scale)
        self.kind = kind
    }

    /// A finished recording. Without a poster a plain dark picture stands in.
    init?(recording: RecordingInfo, poster: CGImage?, url: URL) {
        guard let image = poster ?? Capture.blank(recording.pixelSize) else { return nil }
        self.image = image
        scale = 1
        kind = .recording
        self.recording = recording
        savedURL = url
    }

    private static func blank(_ size: CGSize) -> CGImage? {
        guard let ctx = CGContext(data: nil, width: max(2, Int(size.width / 4)), height: max(2, Int(size.height / 4)), bitsPerComponent: 8,
                                  bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        return ctx.makeImage()
    }

    var pointSize: NSSize { NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale) }

    var nsImage: NSImage {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = pointSize
        let img = NSImage(size: pointSize)
        img.addRepresentation(rep)
        return img
    }

    var fileName: String { fileName(format: Settings.shared.imageFormat) }

    func fileName(format: ImageFormat) -> String {
        let s = Settings.shared
        return FileNaming.fileName(pattern: s.fileNamePattern, date: date, format: format, kind: kind.title,
                                   scale: Int(scale.rounded()), retinaSuffix: s.retinaSuffix)
    }

    /// Encoded bytes in the user's format, with DPI set so Retina images
    /// open at the right size in Preview and other apps.
    func encoded(format: ImageFormat = Settings.shared.imageFormat) -> Data? {
        Capture.encode(image, scale: scale, format: format)
    }

    static func utType(_ format: ImageFormat) -> UTType {
        switch format {
        case .png: return .png
        case .jpg: return .jpeg
        case .heic: return .heic
        case .tiff: return .tiff
        }
    }

    /// Whether ImageIO on this Mac can write the format.
    static func canEncode(_ format: ImageFormat) -> Bool {
        let types = CGImageDestinationCopyTypeIdentifiers() as? [String] ?? []
        return types.contains(utType(format).identifier)
    }

    static func encode(_ image: CGImage, scale: CGFloat, format: ImageFormat) -> Data? {
        let data = NSMutableData()
        let type = utType(format).identifier as CFString
        guard let dest = CGImageDestinationCreateWithData(data, type, 1, nil) else { return nil }
        var props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72 * scale,
            kCGImagePropertyDPIHeight: 72 * scale,
        ]
        if format.isLossy { props[kCGImageDestinationLossyCompressionQuality] = Settings.shared.jpegQuality }
        // JPEG has no alpha: flatten transparent window corners onto white
        // instead of letting them turn black.
        let img = format == .jpg ? (image.flattened(on: .white) ?? image) : image
        CGImageDestinationAddImage(dest, img, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// A file on disk for drag and drop. Reuses the saved file when there is one.
    func fileForDragging() -> URL? {
        if let savedURL, FileManager.default.fileExists(atPath: savedURL.path) { return savedURL }
        if recording != nil { return nil }   // moved or deleted
        if let tempURL, FileManager.default.fileExists(atPath: tempURL.path) { return tempURL }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("Shotter", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(fileName)
        guard let data = encoded(), (try? data.write(to: url)) != nil else { return nil }
        tempURL = url
        return url
    }

    /// The image changed (edited in the annotator): drop stale files.
    func invalidateFiles() { tempURL = nil }

    func copyToClipboard() {
        let pb = NSPasteboard.general
        pb.clearContents()
        if recording != nil {
            // The file itself, so it pastes into Finder, chat apps and mail.
            if let savedURL { pb.writeObjects([savedURL as NSURL]) }
            return
        }
        // Write PNG data plus the image object, so both image-aware apps and
        // apps that only take a file-ish PNG get it.
        let item = NSPasteboardItem()
        if let png = Capture.encode(image, scale: scale, format: .png) { item.setData(png, forType: .png) }
        if let tiff = nsImage.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        pb.writeObjects([item])
    }

    @discardableResult
    func saveToFolder() -> URL? {
        if recording != nil { return savedURL }   // saved when it ended
        let folder = Settings.shared.saveFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = FileNaming.uniqueURL(in: folder, name: fileName)
        guard let data = encoded() else { return nil }
        do {
            try data.write(to: url)
            savedURL = url
            return url
        } catch {
            NSLog("shotter: save failed: \(error)")
            return nil
        }
    }

    func saveAs(from window: NSWindow?) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = fileName
        panel.directoryURL = Settings.shared.saveFolder
        panel.allowedContentTypes = [Capture.utType(Settings.shared.imageFormat)]
        let handler: (NSApplication.ModalResponse) -> Void = { resp in
            guard resp == .OK, let url = panel.url, let data = self.encoded() else { return }
            if (try? data.write(to: url)) != nil { self.savedURL = url }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handler) }
        else { NSApp.activate(ignoringOtherApps: true); handler(panel.runModal()) }
    }

    static func load(from url: URL) -> Capture? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let img = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any]
        let dpi = (props?[kCGImagePropertyDPIWidth] as? Double) ?? 72
        let c = Capture(image: img, scale: CGFloat(max(1, (dpi / 72).rounded())), kind: .opened)
        c.savedURL = url
        return c
    }
}

extension CGImage {
    var hasAlpha: Bool {
        switch alphaInfo { case .none, .noneSkipFirst, .noneSkipLast: return false; default: return true }
    }

    /// The image drawn over a solid color (for formats without alpha).
    func flattened(on color: NSColor) -> CGImage? {
        guard hasAlpha,
              let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.draw(self, in: CGRect(x: 0, y: 0, width: width, height: height))
        return ctx.makeImage()
    }
}
