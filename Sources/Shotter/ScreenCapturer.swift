import AppKit
import ScreenCaptureKit

/// A still of one display, captured at its native pixel scale.
struct DisplaySnapshot: @unchecked Sendable {
    /// The display's frame in Cocoa (bottom-left) screen coordinates.
    let screenFrame: CGRect
    let displayID: CGDirectDisplayID
    let image: CGImage
    /// Pixels per point for `image`.
    let scale: CGFloat
    /// The display's bounds in global top-left (Core Graphics) coordinates.
    let globalFrame: CGRect
}

/// A window on screen, front to back, for hover highlighting.
struct WindowInfo {
    let windowID: CGWindowID
    /// Global top-left coordinates.
    let frame: CGRect
    let ownerName: String
    let title: String
}

enum CaptureError: LocalizedError {
    case noPermission
    case noDisplays
    case windowNotFound
    var errorDescription: String? {
        switch self {
        case .noPermission: return "Shotter needs Screen Recording permission."
        case .noDisplays: return "No displays found to capture."
        case .windowNotFound: return "That window is no longer on screen."
        }
    }
}

enum ScreenCapturer {
    static var hasPermission: Bool { CGPreflightScreenCaptureAccess() }

    static func displayID(of screen: NSScreen) -> CGDirectDisplayID {
        (screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? CGMainDisplayID()
    }

    static func screen(for displayID: CGDirectDisplayID) -> NSScreen? {
        NSScreen.screens.first { self.displayID(of: $0) == displayID }
    }

    /// The SCRunningApplication for shotter itself, so its own panels
    /// (Quick Access thumbnails, pins) never end up in a capture.
    private static func ownApp(in content: SCShareableContent) -> [SCRunningApplication] {
        let pid = ProcessInfo.processInfo.processIdentifier
        return content.applications.filter { $0.processID == pid }
    }

    /// Capture every display at once. Used to freeze the screen before the
    /// selection overlay opens, and for fullscreen captures.
    static func snapshotAllDisplays(includingOwnWindows: [CGWindowID] = []) async throws -> [DisplaySnapshot] {
        let content: SCShareableContent
        do {
            content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        } catch {
            throw hasPermission ? error : CaptureError.noPermission
        }
        let exclude = ownApp(in: content)
        let keep = content.windows.filter { includingOwnWindows.contains($0.windowID) }
        let screens: [(id: CGDirectDisplayID, frame: CGRect, scale: CGFloat)] = await MainActor.run {
            NSScreen.screens.map { (displayID(of: $0), $0.frame, $0.backingScaleFactor) }
        }
        guard !screens.isEmpty else { throw CaptureError.noDisplays }

        return try await withThrowingTaskGroup(of: DisplaySnapshot?.self) { group in
            for screen in screens {
                let id = screen.id
                guard let display = content.displays.first(where: { $0.displayID == id }) else { continue }
                let scale = screen.scale
                let screenFrame = screen.frame
                group.addTask {
                    let filter = SCContentFilter(display: display, excludingApplications: exclude, exceptingWindows: keep)
                    let config = SCStreamConfiguration()
                    config.width = Int(CGFloat(display.width) * scale)
                    config.height = Int(CGFloat(display.height) * scale)
                    config.showsCursor = false
                    config.captureResolution = .best
                    let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
                    return DisplaySnapshot(screenFrame: screenFrame, displayID: id, image: image,
                                           scale: CGFloat(image.width) / CGFloat(display.width),
                                           globalFrame: CGDisplayBounds(id))
                }
            }
            var result: [DisplaySnapshot] = []
            for try await snap in group { if let snap { result.append(snap) } }
            // With the screen locked, ScreenCaptureKit can list no displays
            // while NSScreen still has them. Callers count on at least one.
            guard !result.isEmpty else { throw CaptureError.noDisplays }
            return result
        }
    }

    /// On-screen, normal-level windows front to back, excluding shotter's own.
    static func visibleWindows() -> [WindowInfo] {
        let pid = ProcessInfo.processInfo.processIdentifier
        guard let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] else { return [] }
        return list.compactMap { info in
            guard (info[kCGWindowLayer as String] as? Int) == 0,
                  (info[kCGWindowOwnerPID as String] as? Int32) != pid,
                  let num = info[kCGWindowNumber as String] as? UInt32,
                  let b = info[kCGWindowBounds as String] as? [String: CGFloat],
                  let alpha = info[kCGWindowAlpha as String] as? CGFloat, alpha > 0.01
            else { return nil }
            let frame = CGRect(x: b["X"] ?? 0, y: b["Y"] ?? 0, width: b["Width"] ?? 0, height: b["Height"] ?? 0)
            guard frame.width > 40, frame.height > 40 else { return nil }
            return WindowInfo(windowID: num, frame: frame,
                              ownerName: info[kCGWindowOwnerName as String] as? String ?? "",
                              title: info[kCGWindowName as String] as? String ?? "")
        }
    }

    /// Capture a single window on its own (other windows don't cover it),
    /// with transparent rounded corners, and optionally add a drop shadow.
    static func captureWindow(id: CGWindowID, shadow: Bool) async throws -> (image: CGImage, scale: CGFloat) {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
        guard let window = content.windows.first(where: { $0.windowID == id }) else { throw CaptureError.windowNotFound }
        let filter = SCContentFilter(desktopIndependentWindow: window)
        let config = SCStreamConfiguration()
        let scale = CGFloat(filter.pointPixelScale)
        config.width = Int(filter.contentRect.width * scale)
        config.height = Int(filter.contentRect.height * scale)
        config.showsCursor = false
        config.ignoreShadowsSingleWindow = true
        config.shouldBeOpaque = false
        config.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config)
        return (shadow ? addShadow(to: image, scale: scale) : image, scale)
    }

    /// Pad the image with transparency and draw a soft macOS-like shadow.
    static func addShadow(to image: CGImage, scale: CGFloat) -> CGImage {
        let blur = 28 * scale, yOffset = 12 * scale
        let pad = Int(blur * 1.6)
        let w = image.width + pad * 2, h = image.height + pad * 2
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return image }
        ctx.setShadow(offset: CGSize(width: 0, height: -yOffset), blur: blur, color: NSColor.black.withAlphaComponent(0.45).cgColor)
        ctx.draw(image, in: CGRect(x: pad, y: pad, width: image.width, height: image.height))
        return ctx.makeImage() ?? image
    }
}

extension CGImage {
    func cropped(toPixels r: CGRect) -> CGImage? { cropping(to: r.integral) }

    /// Downscale to 1x when the user turned Retina output off.
    func scaled(by factor: CGFloat) -> CGImage {
        guard factor != 1 else { return self }
        let w = max(1, Int(CGFloat(width) * factor)), h = max(1, Int(CGFloat(height) * factor))
        guard let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return self }
        ctx.interpolationQuality = .high
        ctx.draw(self, in: CGRect(x: 0, y: 0, width: w, height: h))
        return ctx.makeImage() ?? self
    }
}
