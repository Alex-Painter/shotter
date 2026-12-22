import AppKit
import ShotterCore

/// What happens after a capture. Like CleanShot these combine: show the
/// overlay and also copy, or save and also pin, and so on.
enum AfterCaptureAction: String, CaseIterable {
    case showOverlay, copy, save, annotate, pin
    var title: String {
        switch self {
        case .showOverlay: return "Show Quick Access Overlay"
        case .copy: return "Copy file to clipboard"
        case .save: return "Save"
        case .annotate: return "Open Annotate tool"
        case .pin: return "Pin to the screen"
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
    var isLeft: Bool { self == .bottomLeft || self == .topLeft }
    var isBottom: Bool { self == .bottomLeft || self == .bottomRight }
}

enum OverlaySize: String, CaseIterable {
    case small, medium, large
    var title: String { rawValue.capitalized }
    var factor: CGFloat { switch self { case .small: return 0.75; case .medium: return 1; case .large: return 1.35 } }
}

/// What an auto-closing overlay does with its capture.
enum OverlayCloseAction: String, CaseIterable {
    case close, save
    var title: String { self == .close ? "Close (keep in history)" : "Save to folder" }
}

/// How long a Quick Access thumbnail stays before it closes itself. 0 = never.
enum OverlayAutoClose {
    static let defaultSeconds = 10
    static let choices = [3, 5, 10, 15, 30, 60]
    static func title(_ secs: Int) -> String {
        secs <= 0 ? "Never" : secs < 60 ? "After \(secs) seconds" : "After \(secs / 60) minute\(secs >= 120 ? "s" : "")"
    }
}

enum OverlayDisplay: String, CaseIterable {
    case withCursor, main
    var title: String { self == .withCursor ? "Display with the pointer" : "Main display" }
}

/// How window captures look.
enum WindowCaptureStyle: String, CaseIterable {
    case shadow, transparent, background
    var title: String {
        switch self {
        case .shadow: return "Transparent with shadow"
        case .transparent: return "Transparent, no shadow"
        case .background: return "On a background"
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
            "FileNamePattern": FileNaming.defaultPattern,
            "RetinaSuffix": true,
            "AfterCapture": AfterCaptureAction.showOverlay.rawValue,
            "AlsoCopyToClipboard": false,
            "OverlayCorner": OverlayCorner.bottomLeft.rawValue,
            "OverlaySize": OverlaySize.medium.rawValue,
            "OverlayAutoCloseSeconds": OverlayAutoClose.defaultSeconds,
            "OverlayAutoCloseAction": OverlayCloseAction.close.rawValue,
            "OverlayDisplay": OverlayDisplay.withCursor.rawValue,
            "ShowMagnifier": true,
            "ShowCrosshair": true,
            "FreezeScreen": true,
            "DimScreen": true,
            "RetinaOutput": true,
            "WindowCaptureStyle": WindowCaptureStyle.shadow.rawValue,
            "FullscreenAllDisplays": false,
            "PlaySound": true,
            "HasCompletedOnboarding": false,
            "HideDesktopIcons": false,
            "SelfTimerSeconds": 5,
            "ScrollAutoScroll": true,
            "RecordingFormat": RecordingFormat.mp4.rawValue,
            "RecordingFPS": 30,
            "RecordingRetina": true,
            "RecordingCursor": true,
            "RecordingClicks": false,
            "RecordingSystemAudio": true,
            "RecordingMicrophone": false,
            "RecordingCountdown": 3,
            "GIFFPS": 15,
            "GIFWidth": 800,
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

    private func bool(_ k: String) -> Bool { d.bool(forKey: k) }

    var saveFolder: URL {
        get { URL(fileURLWithPath: (d.string(forKey: "SaveFolder")! as NSString).expandingTildeInPath, isDirectory: true) }
        set { d.set(newValue.path, forKey: "SaveFolder") }
    }
    var imageFormat: ImageFormat {
        get {
            let f = ImageFormat(rawValue: d.string(forKey: "ImageFormat") ?? "") ?? .png
            return Capture.canEncode(f) ? f : .png
        }
        set { d.set(newValue.rawValue, forKey: "ImageFormat") }
    }
    var jpegQuality: Double { get { d.double(forKey: "JPEGQuality") } set { d.set(newValue, forKey: "JPEGQuality") } }
    var fileNamePattern: String {
        get { d.string(forKey: "FileNamePattern") ?? FileNaming.defaultPattern }
        set { d.set(newValue, forKey: "FileNamePattern") }
    }
    var retinaSuffix: Bool { get { bool("RetinaSuffix") } set { d.set(newValue, forKey: "RetinaSuffix") } }

    /// The after-capture actions. Stored as a list; `-AfterCapture X` on the
    /// command line (or the old single-choice key) wins, so scripts can pin
    /// the behavior for a run.
    var afterCaptureActions: Set<AfterCaptureAction> {
        get {
            let args = d.volatileDomain(forName: UserDefaults.argumentDomain)
            if args["AfterCaptureActions"] == nil, let one = args["AfterCapture"] as? String,
               let a = AfterCaptureAction(rawValue: one) {
                return [a]
            }
            if let list = d.array(forKey: "AfterCaptureActions") as? [String] {
                return Set(list.compactMap(AfterCaptureAction.init(rawValue:)))
            }
            var s: Set<AfterCaptureAction> = [AfterCaptureAction(rawValue: d.string(forKey: "AfterCapture") ?? "") ?? .showOverlay]
            if bool("AlsoCopyToClipboard") { s.insert(.copy) }
            return s
        }
        set { d.set(AfterCaptureAction.allCases.filter(newValue.contains).map(\.rawValue), forKey: "AfterCaptureActions") }
    }
    /// The first action, for status reports and simple displays.
    var afterCapture: AfterCaptureAction {
        AfterCaptureAction.allCases.first(where: afterCaptureActions.contains) ?? .showOverlay
    }
    var overlayCorner: OverlayCorner {
        get { OverlayCorner(rawValue: d.string(forKey: "OverlayCorner") ?? "") ?? .bottomLeft }
        set { d.set(newValue.rawValue, forKey: "OverlayCorner") }
    }
    var overlaySize: OverlaySize {
        get { OverlaySize(rawValue: d.string(forKey: "OverlaySize") ?? "") ?? .medium }
        set { d.set(newValue.rawValue, forKey: "OverlaySize") }
    }
    var overlayAutoCloseSeconds: Int { get { d.integer(forKey: "OverlayAutoCloseSeconds") } set { d.set(newValue, forKey: "OverlayAutoCloseSeconds") } }
    var overlayAutoCloseAction: OverlayCloseAction {
        get { OverlayCloseAction(rawValue: d.string(forKey: "OverlayAutoCloseAction") ?? "") ?? .close }
        set { d.set(newValue.rawValue, forKey: "OverlayAutoCloseAction") }
    }
    var overlayDisplay: OverlayDisplay {
        get { OverlayDisplay(rawValue: d.string(forKey: "OverlayDisplay") ?? "") ?? .withCursor }
        set { d.set(newValue.rawValue, forKey: "OverlayDisplay") }
    }
    var showMagnifier: Bool { get { bool("ShowMagnifier") } set { d.set(newValue, forKey: "ShowMagnifier") } }
    var showCrosshair: Bool { get { bool("ShowCrosshair") } set { d.set(newValue, forKey: "ShowCrosshair") } }
    var freezeScreen: Bool { get { bool("FreezeScreen") } set { d.set(newValue, forKey: "FreezeScreen") } }
    var dimScreen: Bool { get { bool("DimScreen") } set { d.set(newValue, forKey: "DimScreen") } }
    var retinaOutput: Bool { get { bool("RetinaOutput") } set { d.set(newValue, forKey: "RetinaOutput") } }
    var windowCaptureStyle: WindowCaptureStyle {
        get {
            // Older builds stored a plain on/off shadow switch.
            let persisted = d.persistentDomain(forName: Bundle.main.bundleIdentifier ?? "")?["WindowCaptureStyle"]
            if persisted == nil, d.object(forKey: "WindowShadow") != nil {
                return bool("WindowShadow") ? .shadow : .transparent
            }
            return WindowCaptureStyle(rawValue: d.string(forKey: "WindowCaptureStyle") ?? "") ?? .shadow
        }
        set { d.set(newValue.rawValue, forKey: "WindowCaptureStyle"); d.removeObject(forKey: "WindowShadow") }
    }
    var fullscreenAllDisplays: Bool { get { bool("FullscreenAllDisplays") } set { d.set(newValue, forKey: "FullscreenAllDisplays") } }
    var playSound: Bool { get { bool("PlaySound") } set { d.set(newValue, forKey: "PlaySound") } }
    var hideDesktopIcons: Bool { get { bool("HideDesktopIcons") } set { d.set(newValue, forKey: "HideDesktopIcons") } }
    var hasCompletedOnboarding: Bool { get { bool("HasCompletedOnboarding") } set { d.set(newValue, forKey: "HasCompletedOnboarding") } }
    var selfTimerSeconds: Int { get { max(1, d.integer(forKey: "SelfTimerSeconds")) } set { d.set(newValue, forKey: "SelfTimerSeconds") } }
    var scrollAutoScroll: Bool { get { bool("ScrollAutoScroll") } set { d.set(newValue, forKey: "ScrollAutoScroll") } }
    // Screen recording
    var recordingFormat: RecordingFormat {
        get { RecordingFormat(rawValue: d.string(forKey: "RecordingFormat") ?? "") ?? .mp4 }
        set { d.set(newValue.rawValue, forKey: "RecordingFormat") }
    }
    var recordingFPS: Int { get { min(max(d.integer(forKey: "RecordingFPS"), 5), 60) } set { d.set(newValue, forKey: "RecordingFPS") } }
    var recordingRetina: Bool { get { bool("RecordingRetina") } set { d.set(newValue, forKey: "RecordingRetina") } }
    var recordingCursor: Bool { get { bool("RecordingCursor") } set { d.set(newValue, forKey: "RecordingCursor") } }
    var recordingClicks: Bool { get { bool("RecordingClicks") } set { d.set(newValue, forKey: "RecordingClicks") } }
    var recordingSystemAudio: Bool { get { bool("RecordingSystemAudio") } set { d.set(newValue, forKey: "RecordingSystemAudio") } }
    var recordingMicrophone: Bool { get { bool("RecordingMicrophone") } set { d.set(newValue, forKey: "RecordingMicrophone") } }
    var recordingCountdown: Int { get { max(0, d.integer(forKey: "RecordingCountdown")) } set { d.set(newValue, forKey: "RecordingCountdown") } }
    var gifFPS: Int { get { min(max(d.integer(forKey: "GIFFPS"), 1), 50) } set { d.set(newValue, forKey: "GIFFPS") } }
    /// Widest GIF in pixels. 0 keeps the recorded size.
    var gifWidth: Int { get { max(0, d.integer(forKey: "GIFWidth")) } set { d.set(newValue, forKey: "GIFWidth") } }
    /// Gradient index behind window captures in the "background" style.
    var windowBackgroundGradient: Int { get { d.integer(forKey: "WindowBackgroundGradient") } set { d.set(newValue, forKey: "WindowBackgroundGradient") } }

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
