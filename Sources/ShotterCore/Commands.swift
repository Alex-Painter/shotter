import Foundation

/// Every action shotter can run. Global hotkeys, the menu bar menu and the
/// shotter:// URL scheme all go through this, so they stay in step.
public enum CaptureCommand: String, CaseIterable, Codable {
    case captureArea = "capture-area"
    case captureWindow = "capture-window"
    case captureFullscreen = "capture-fullscreen"
    case capturePrevious = "capture-previous"
    case captureText = "capture-text"
    case selfTimer = "self-timer"
    case openAnnotate = "open-annotate"
    case pinLast = "pin-last"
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
        case .captureText: return "Capture Text (OCR)"
        case .selfTimer: return "Self-Timer (5 s, Fullscreen)"
        case .openAnnotate: return "Open Image in Annotator…"
        case .pinLast: return "Pin Last Capture"
        case .history: return "Capture History…"
        case .settings: return "Settings…"
        case .status: return "Write Status"
        }
    }

    /// Commands that get a global hotkey.
    public static let hotkeyable: [CaptureCommand] = [
        .captureArea, .captureWindow, .captureFullscreen, .capturePrevious, .captureText, .selfTimer,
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
