import Foundation

/// Every action shotter can run. Global hotkeys, the menu bar menu and the
/// shotter:// URL scheme all go through this, so they stay in step.
public enum CaptureCommand: String, CaseIterable, Codable {
    case captureArea = "capture-area"
    case captureWindow = "capture-window"
    case captureFullscreen = "capture-fullscreen"
    case capturePrevious = "capture-previous"
    case captureText = "capture-text"
    case scrollingCapture = "capture-scrolling"
    case allInOne = "all-in-one"
    case selfTimer = "self-timer"
    case recordArea = "record-area"
    case recordWindow = "record-window"
    case recordFullscreen = "record-fullscreen"
    case pauseRecording = "pause-recording"
    case stopRecording = "stop-recording"
    case annotateClipboard = "open-clipboard"
    case toggleDesktopIcons = "toggle-desktop-icons"
    case restoreRecent = "restore-recent"
    case pickColor = "pick-color"
    case openAnnotate = "open-annotate"
    case pinLast = "pin-last"
    case unlockPins = "unlock-pins"
    case history = "history"
    case settings = "settings"
    /// Writes a JSON status report (for scripts and the verification skill).
    case status = "status"

    public var title: String {
        switch self {
        case .captureArea: return "Capture Area"
        case .captureWindow: return "Capture Window"
        case .captureFullscreen: return "Capture Fullscreen"
        case .capturePrevious: return "Capture Previous Area"
        case .captureText: return "Capture Text"
        case .scrollingCapture: return "Scrolling Capture"
        case .allInOne: return "All-In-One"
        case .selfTimer: return "Self-Timer"
        case .recordArea: return "Record Area or Window"
        case .recordWindow: return "Record Window"
        case .recordFullscreen: return "Record Fullscreen"
        case .pauseRecording: return "Pause or Resume Recording"
        case .stopRecording: return "Stop Recording"
        case .annotateClipboard: return "Annotate Image from Clipboard"
        case .toggleDesktopIcons: return "Toggle Desktop Icons"
        case .restoreRecent: return "Restore Recently Closed"
        case .pickColor: return "Pick Color"
        case .openAnnotate: return "Open Image…"
        case .pinLast: return "Pin Last Capture"
        case .unlockPins: return "Unlock Pinned Screenshots"
        case .history: return "Capture History…"
        case .settings: return "Settings…"
        case .status: return "Write Status"
        }
    }

    /// Commands that get a global hotkey.
    public static let hotkeyable: [CaptureCommand] = [
        .allInOne, .captureArea, .captureWindow, .captureFullscreen, .capturePrevious, .scrollingCapture,
        .captureText, .selfTimer, .recordArea, .recordWindow, .recordFullscreen, .pauseRecording, .stopRecording, .pinLast, .annotateClipboard, .openAnnotate, .history, .toggleDesktopIcons, .restoreRecent, .pickColor,
        .unlockPins,
    ]
}

/// Parsed shotter:// URL. Examples:
///   shotter://capture-area
///   shotter://open-annotate?path=/tmp/a.png
public struct URLCommand: Equatable {
    public var command: CaptureCommand
    public var parameters: [String: String]

    public init?(url: URL) {
        guard url.scheme?.lowercased() == "shotter" else { return nil }
        // Accept both shotter://capture-area and shotter:capture-area
        let name = (url.host ?? url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))).lowercased()
        guard let cmd = CaptureCommand(rawValue: name) else { return nil }
        command = cmd
        var params: [String: String] = [:]
        URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.forEach { params[$0.name] = $0.value ?? "" }
        parameters = params
    }
}
