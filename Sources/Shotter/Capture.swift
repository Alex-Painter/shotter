import AppKit
import ImageIO
import UniformTypeIdentifiers
import ShotterCore

enum CaptureKind: String { case area, window, fullscreen, previous, annotated, opened }

/// One screenshot as it moves through the app: overlay, editor, pin, file.
final class Capture {
    var image: CGImage
    /// Pixels per point. 2 on Retina, so the image shows at its real size.
    var scale: CGFloat
    let kind: CaptureKind
    let date = Date()
    /// Where the user saved it, if they did.
    var savedURL: URL?
    private var tempURL: URL?

    init(image: CGImage, scale: CGFloat, kind: CaptureKind) {
        self.image = image
        self.scale = max(1, scale)
        self.kind = kind
    }

    var pointSize: NSSize { NSSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale) }

    var nsImage: NSImage {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = pointSize
        let img = NSImage(size: pointSize)
        img.addRepresentation(rep)
        return img
    }

    var fileName: String { FileNaming.fileName(date: date, format: Settings.shared.imageFormat) }

    /// Encoded bytes in the user's format, with DPI set so Retina images
    /// open at the right size in Preview and other apps.
    func encoded(format: ImageFormat = Settings.shared.imageFormat) -> Data? {
        Capture.encode(image, scale: scale, format: format)
    }

    static func encode(_ image: CGImage, scale: CGFloat, format: ImageFormat) -> Data? {
        let data = NSMutableData()
        let type = (format == .png ? UTType.png : UTType.jpeg).identifier as CFString
        guard let dest = CGImageDestinationCreateWithData(data, type, 1, nil) else { return nil }
        var props: [CFString: Any] = [
            kCGImagePropertyDPIWidth: 72 * scale,
            kCGImagePropertyDPIHeight: 72 * scale,
        ]
        if format == .jpg { props[kCGImageDestinationLossyCompressionQuality] = Settings.shared.jpegQuality }
        CGImageDestinationAddImage(dest, image, props as CFDictionary)
        guard CGImageDestinationFinalize(dest) else { return nil }
        return data as Data
    }

    /// A file on disk for drag and drop. Reuses the saved file when there is one.
    func fileForDragging() -> URL? {
        if let savedURL, FileManager.default.fileExists(atPath: savedURL.path) { return savedURL }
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
        // Write PNG data plus the image object, so both image-aware apps and
        // apps that only take a file-ish PNG get it.
        let item = NSPasteboardItem()
        if let png = Capture.encode(image, scale: scale, format: .png) { item.setData(png, forType: .png) }
        if let tiff = nsImage.tiffRepresentation { item.setData(tiff, forType: .tiff) }
        pb.writeObjects([item])
    }

    @discardableResult
    func saveToFolder() -> URL? {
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
        panel.allowedContentTypes = [Settings.shared.imageFormat == .png ? .png : .jpeg]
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
