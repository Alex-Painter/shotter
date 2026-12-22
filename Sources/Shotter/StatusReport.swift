import AppKit
import ShotterCore

/// A JSON snapshot of the running app, written on launch and on
/// `shotter://status`. Scripts (and the verify-shotter skill) read it to
/// check permission, hotkeys and what the last capture produced.
@MainActor
enum StatusReport {
    static var defaultURL: URL {
        Settings.shared.dataDirectory.appendingPathComponent("status.json")
    }

    static func write(to path: String? = nil) {
        let url = path.map { URL(fileURLWithPath: ($0 as NSString).expandingTildeInPath) } ?? defaultURL
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let s = Settings.shared
        var hotkeys: [String: String] = [:]
        for c in CaptureCommand.hotkeyable { hotkeys[c.rawValue] = s.shortcut(for: c)?.displayString ?? "" }
        var last: [String: Any] = [:]
        if let c = CaptureCoordinator.shared.lastCapture {
            last = ["kind": c.kind.rawValue, "pixelWidth": c.image.width, "pixelHeight": c.image.height,
                    "scale": c.scale, "savedPath": c.savedURL?.path ?? NSNull(), "date": ISO8601DateFormatter().string(from: c.date)]
        }
        var lastRecording: [String: Any] = [:]
        if let c = CaptureCoordinator.shared.lastRecording, let r = c.recording {
            lastRecording = ["format": r.format.rawValue, "seconds": r.duration, "pixelWidth": Int(r.pixelSize.width),
                             "pixelHeight": Int(r.pixelSize.height), "savedPath": c.savedURL?.path ?? NSNull()]
        }
        // Window frames in global top-left coordinates (what CGEvent uses),
        // so scripts can point at a thumbnail or pin.
        let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
        func topLeft(_ f: NSRect) -> [Int] { [Int(f.minX), Int(primaryHeight - f.maxY), Int(f.width), Int(f.height)] }
        let thumbFrames = QuickAccessController.shared.panels.map { topLeft($0.frame) }
        let pinFrames = PinWindow.all.map { topLeft($0.frame) }
        let editorFrames = AnnotateWindowController.frames.map { topLeft($0) }
        let info = Bundle.main.infoDictionary ?? [:]
        let report: [String: Any] = [
            "app": "Shotter",
            "version": info["CFBundleShortVersionString"] ?? "",
            "build": info["CFBundleVersion"] ?? "",
            "pid": ProcessInfo.processInfo.processIdentifier,
            "bundlePath": Bundle.main.bundlePath,
            "writtenAt": ISO8601DateFormatter().string(from: Date()),
            "screenRecordingPermission": ScreenCapturer.hasPermission,
            "hotkeys": hotkeys,
            "failedHotkeys": HotKeyManager.shared.failed.map(\.rawValue),
            "systemScreenshotShortcutsDisabled": SystemScreenshotShortcuts.areDisabled,
            "saveFolder": s.saveFolder.path,
            "dataDirectory": s.dataDirectory.path,
            "afterCapture": s.afterCapture.rawValue,
            "imageFormat": s.imageFormat.rawValue,
            "quickAccessThumbnails": QuickAccessController.shared.panels.count,
            "quickAccessFrames": thumbFrames,
            "pins": PinWindow.all.count,
            "pinFrames": pinFrames,
            "pinsLocked": PinWindow.all.filter(\.locked).count,
            "pinOpacities": PinWindow.all.map { Double(($0.alphaValue * 100).rounded()) / 100 },
            "editorsOpen": AnnotateWindowController.openCount,
            "editorFrames": editorFrames,
            "selectionOverlayActive": SelectionOverlay.isActive,
            "historyCount": HistoryStore.shared.items.count,
            "lastCapture": last.isEmpty ? NSNull() : last,
            "recordingState": RecordingController.current?.state.rawValue ?? "idle",
            "recordingSeconds": RecordingController.current?.elapsed ?? 0,
            "recordingBarFrame": RecordingController.current.map { topLeft($0.barFrame) } ?? [],
            "lastRecording": lastRecording.isEmpty ? NSNull() : lastRecording,
            "afterCaptureActions": AfterCaptureAction.allCases.filter(s.afterCaptureActions.contains).map(\.rawValue),
            "lastRecognizedText": TextRecognizer.lastText ?? NSNull(),
            "scrollingCaptureActive": ScrollingCaptureController.isActive,
            "editorZoomPercent": AnnotateWindowController.front?.canvas.zoomPercent ?? NSNull(),
            "favoriteColors": FavoriteColors.all.map(\.hexString),
            "desktopIconsHidden": DesktopIconHider.shared.pinnedHidden,
        ]
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys]) {
            try? data.write(to: url, options: .atomic)
        }
    }
}
