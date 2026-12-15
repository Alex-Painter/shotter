import AppKit
import ShotterCore

enum AfterCaptureAction: String, CaseIterable {
    case showOverlay, copy, save, annotate, pin
    var title: String {
        switch self {
        case .showOverlay: return "Show Quick Access Overlay"
        case .copy: return "Copy to clipboard"
        case .save: return "Save to folder"
        case .annotate: return "Open annotator"
        case .pin: return "Pin to screen"
        }
    }
}

enum OverlayCorner: String, CaseIterable {
    case bottomLeft, bottomRight, topLeft, topRight
    var title: String {
        switch self {
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        }
    }
}

/// UserDefaults-backed settings. Any key can be overridden at launch with
/// `-Key value` arguments (NSArgumentDomain), which the verification skill
/// uses to point saves at a scratch folder.
final class Settings {
    static let shared = Settings()
    private let d = UserDefaults.standard

    private init() {
        d.register(defaults: [
            "SaveFolder": (FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask).first?.path ?? NSHomeDirectory()),
            "ImageFormat": ImageFormat.png.rawValue,
            "JPEGQuality": 0.9,
            "AfterCapture": AfterCaptureAction.showOverlay.rawValue,
            "AlsoCopyToClipboard": false,
            "OverlayCorner": OverlayCorner.bottomLeft.rawValue,
            "OverlayAutoCloseSeconds": 0,
            "ShowMagnifier": true,
            "ShowCrosshair": true,
            "RetinaOutput": true,
            "WindowShadow": true,
            "PlaySound": true,
            "HasCompletedOnboarding": false,
            "HideDesktopIcons": false,
            "SelfTimerSeconds": 5,
        ])
    }

    /// History and status live here. Overridable with `-DataDir <path>` so a
    /// verification run doesn't touch the real history.
    var dataDirectory: URL {
        if let p = d.string(forKey: "DataDir"), !p.isEmpty {
            return URL(fileURLWithPath: (p as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Shotter", isDirectory: true)
    }

    var saveFolder: URL {
        get { URL(fileURLWithPath: (d.string(forKey: "SaveFolder")! as NSString).expandingTildeInPath, isDirectory: true) }
        set { d.set(newValue.path, forKey: "SaveFolder") }
    }
    var imageFormat: ImageFormat {
        get { ImageFormat(rawValue: d.string(forKey: "ImageFormat") ?? "") ?? .png }
        set { d.set(newValue.rawValue, forKey: "ImageFormat") }
    }
    var jpegQuality: Double { get { d.double(forKey: "JPEGQuality") } set { d.set(newValue, forKey: "JPEGQuality") } }
    var afterCapture: AfterCaptureAction {
        get { AfterCaptureAction(rawValue: d.string(forKey: "AfterCapture") ?? "") ?? .showOverlay }
        set { d.set(newValue.rawValue, forKey: "AfterCapture") }
    }
    var alsoCopyToClipboard: Bool { get { d.bool(forKey: "AlsoCopyToClipboard") } set { d.set(newValue, forKey: "AlsoCopyToClipboard") } }
    var overlayCorner: OverlayCorner {
        get { OverlayCorner(rawValue: d.string(forKey: "OverlayCorner") ?? "") ?? .bottomLeft }
        set { d.set(newValue.rawValue, forKey: "OverlayCorner") }
    }
    var overlayAutoCloseSeconds: Int { get { d.integer(forKey: "OverlayAutoCloseSeconds") } set { d.set(newValue, forKey: "OverlayAutoCloseSeconds") } }
    var showMagnifier: Bool { get { d.bool(forKey: "ShowMagnifier") } set { d.set(newValue, forKey: "ShowMagnifier") } }
    var showCrosshair: Bool { get { d.bool(forKey: "ShowCrosshair") } set { d.set(newValue, forKey: "ShowCrosshair") } }
    var retinaOutput: Bool { get { d.bool(forKey: "RetinaOutput") } set { d.set(newValue, forKey: "RetinaOutput") } }
    var windowShadow: Bool { get { d.bool(forKey: "WindowShadow") } set { d.set(newValue, forKey: "WindowShadow") } }
    var playSound: Bool { get { d.bool(forKey: "PlaySound") } set { d.set(newValue, forKey: "PlaySound") } }
    var hideDesktopIcons: Bool { get { d.bool(forKey: "HideDesktopIcons") } set { d.set(newValue, forKey: "HideDesktopIcons") } }
    var hasCompletedOnboarding: Bool { get { d.bool(forKey: "HasCompletedOnboarding") } set { d.set(newValue, forKey: "HasCompletedOnboarding") } }

    func shortcut(for command: CaptureCommand) -> Shortcut? {
        let key = "Shortcut.\(command.rawValue)"
        if let data = d.data(forKey: key) {
            // An empty object means "no shortcut" (the user cleared it).
            if data.isEmpty { return nil }
            return try? JSONDecoder().decode(Shortcut.self, from: data)
        }
        return Shortcut.defaults[command]
    }

    func setShortcut(_ s: Shortcut?, for command: CaptureCommand) {
        let key = "Shortcut.\(command.rawValue)"
        if let s { d.set(try? JSONEncoder().encode(s), forKey: key) } else { d.set(Data(), forKey: key) }
        NotificationCenter.default.post(name: .shortcutsChanged, object: nil)
    }

    /// Last area selection, for Capture Previous Area. Global top-left coords.
    var previousArea: (displayID: CGDirectDisplayID, rect: CGRect)? {
        get {
            guard let a = d.array(forKey: "PreviousArea") as? [Double], a.count == 5 else { return nil }
            return (CGDirectDisplayID(a[0]), CGRect(x: a[1], y: a[2], width: a[3], height: a[4]))
        }
        set {
            if let v = newValue {
                d.set([Double(v.displayID), v.rect.minX, v.rect.minY, v.rect.width, v.rect.height], forKey: "PreviousArea")
            } else { d.removeObject(forKey: "PreviousArea") }
        }
    }
}

extension Notification.Name {
    static let shortcutsChanged = Notification.Name("ShotterShortcutsChanged")
}
