import AppKit
import SwiftUI
import ServiceManagement
import ShotterCore

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private static var shared: SettingsWindowController?

    static func show() {
        if shared == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 500),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
            win.title = "Shotter Settings"
            win.isReleasedWhenClosed = false
            win.contentView = NSHostingView(rootView: SettingsView())
            win.center()
            let c = SettingsWindowController(window: win)
            win.delegate = c
            shared = c
            AppPolicy.windowOpened()
        }
        shared?.showWindow(nil)
        shared?.window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        SettingsWindowController.shared = nil
        AppPolicy.windowClosed()
    }
}

/// Bridges Settings (UserDefaults) to SwiftUI.
final class SettingsModel: ObservableObject {
    private let s = Settings.shared
    @Published var saveFolder: String { didSet { s.saveFolder = URL(fileURLWithPath: saveFolder) } }
    @Published var format: ImageFormat { didSet { s.imageFormat = format } }
    @Published var jpegQuality: Double { didSet { s.jpegQuality = jpegQuality } }
    @Published var afterCapture: AfterCaptureAction { didSet { s.afterCapture = afterCapture } }
    @Published var alsoCopy: Bool { didSet { s.alsoCopyToClipboard = alsoCopy } }
    @Published var corner: OverlayCorner { didSet { s.overlayCorner = corner } }
    @Published var autoClose: Int { didSet { s.overlayAutoCloseSeconds = autoClose } }
    @Published var magnifier: Bool { didSet { s.showMagnifier = magnifier } }
    @Published var crosshair: Bool { didSet { s.showCrosshair = crosshair } }
    @Published var retina: Bool { didSet { s.retinaOutput = retina } }
    @Published var windowShadow: Bool { didSet { s.windowShadow = windowShadow } }
    @Published var sound: Bool { didSet { s.playSound = sound } }
    @Published var hideIcons: Bool { didSet { s.hideDesktopIcons = hideIcons } }
    @Published var timer: Int { didSet { UserDefaults.standard.set(timer, forKey: "SelfTimerSeconds") } }
    @Published var historyEnabled: Bool { didSet { HistoryStore.shared.enabled = historyEnabled } }
    @Published var historyDays: Int { didSet { HistoryStore.shared.retentionDays = historyDays } }
    @Published var launchAtLogin: Bool {
        didSet {
            do {
                if launchAtLogin { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch { NSLog("shotter: login item: \(error)") }
        }
    }

    init() {
        saveFolder = s.saveFolder.path
        format = s.imageFormat
        jpegQuality = s.jpegQuality
        afterCapture = s.afterCapture
        alsoCopy = s.alsoCopyToClipboard
        corner = s.overlayCorner
        autoClose = s.overlayAutoCloseSeconds
        magnifier = s.showMagnifier
        crosshair = s.showCrosshair
        retina = s.retinaOutput
        windowShadow = s.windowShadow
        sound = s.playSound
        hideIcons = s.hideDesktopIcons
        timer = UserDefaults.standard.integer(forKey: "SelfTimerSeconds")
        historyEnabled = HistoryStore.shared.enabled
        historyDays = HistoryStore.shared.retentionDays
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    func chooseFolder() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.canCreateDirectories = true
        p.directoryURL = URL(fileURLWithPath: saveFolder)
        if p.runModal() == .OK, let url = p.url { saveFolder = url.path }
    }
}

struct SettingsView: View {
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            CaptureSettings().tabItem { Label("Capture", systemImage: "camera.viewfinder") }
            ShortcutSettings().tabItem { Label("Shortcuts", systemImage: "command") }
            HistorySettings().tabItem { Label("History", systemImage: "clock") }
        }
        .padding(20)
        .frame(width: 620, height: 500)
    }
}

struct GeneralSettings: View {
    @StateObject private var m = SettingsModel()
    var body: some View {
        Form {
            Section {
                Toggle("Launch Shotter at login", isOn: $m.launchAtLogin)
                Toggle("Play a sound when capturing", isOn: $m.sound)
            }
            Section("After capture") {
                Picker("Action", selection: $m.afterCapture) {
                    ForEach(AfterCaptureAction.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Toggle("Also copy every capture to the clipboard", isOn: $m.alsoCopy)
            }
            Section("Quick Access Overlay") {
                Picker("Position", selection: $m.corner) {
                    ForEach(OverlayCorner.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Close automatically", selection: $m.autoClose) {
                    Text("Never").tag(0)
                    ForEach([5, 10, 20, 30, 60], id: \.self) { Text("After \($0) seconds").tag($0) }
                }
            }
            Section("Saving") {
                HStack {
                    Text("Save to")
                    Spacer()
                    Text((m.saveFolder as NSString).abbreviatingWithTildeInPath).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Button("Choose…") { m.chooseFolder() }
                }
                Picker("Format", selection: $m.format) {
                    Text("PNG").tag(ImageFormat.png)
                    Text("JPEG").tag(ImageFormat.jpg)
                }
                if m.format == .jpg {
                    Slider(value: $m.jpegQuality, in: 0.5...1) { Text("JPEG quality") }
                }
                Toggle("Save at Retina resolution (2x)", isOn: $m.retina)
            }
        }
        .formStyle(.grouped)
    }
}

struct CaptureSettings: View {
    @StateObject private var m = SettingsModel()
    var body: some View {
        Form {
            Section("Area selection") {
                Toggle("Show magnifier", isOn: $m.magnifier)
                Toggle("Show crosshair", isOn: $m.crosshair)
            }
            Section("Window capture") {
                Toggle("Include window shadow", isOn: $m.windowShadow)
            }
            Section("Other") {
                Toggle("Hide desktop icons while capturing", isOn: $m.hideIcons)
                Picker("Self-timer", selection: $m.timer) {
                    ForEach([2, 3, 5, 10, 15], id: \.self) { Text("\($0) seconds").tag($0) }
                }
            }
            Section {
                Text("While selecting an area: hold Space to move the selection, Shift for a square, Option to draw from the center, arrow keys to nudge by a point (Shift: 10), Return to capture the window under the cursor or the whole screen, Esc to cancel.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct ShortcutSettings: View {
    var body: some View {
        Form {
            Section {
                ForEach(CaptureCommand.hotkeyable, id: \.self) { cmd in
                    HStack {
                        Text(cmd.title)
                        Spacer()
                        ShortcutRecorder(command: cmd)
                    }
                }
            } footer: {
                Text("To use ⇧⌘3, ⇧⌘4 and ⇧⌘5, turn off the macOS screenshot shortcuts in System Settings → Keyboard → Keyboard Shortcuts → Screenshots. The setup window can do this for you.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section {
                Button("Open Setup…") { OnboardingWindowController.show() }
                Button("Reset to Defaults") {
                    for c in CaptureCommand.hotkeyable { Settings.shared.setShortcut(Shortcut.defaults[c], for: c) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Click, then press the new key combination. Delete clears it, Esc cancels.
struct ShortcutRecorder: View {
    let command: CaptureCommand
    @State private var recording = false
    @State private var current: Shortcut?
    @State private var monitor: Any?

    var body: some View {
        HStack(spacing: 4) {
            Button(action: toggle) {
                Text(recording ? "Press keys…" : (current?.displayString ?? "None"))
                    .frame(minWidth: 110)
            }
            .accessibilityIdentifier("shortcut.\(command.rawValue)")
            if current != nil && !recording {
                Button { set(nil) } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.borderless)
            }
        }
        .onAppear { current = Settings.shared.shortcut(for: command) }
        .onDisappear { stop() }
    }

    private func toggle() { recording ? stop() : start() }

    private func start() {
        recording = true
        HotKeyManager.shared.suspend()
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            switch e.keyCode {
            case 53: stop()
            case 51, 117: set(nil); stop()
            default:
                let mods = e.modifierFlags.carbonFlags
                // Require a modifier, except for function keys.
                let isF = (0x60...0x7A).contains(Int(e.keyCode))
                guard mods != 0 || isF else { NSSound.beep(); return nil }
                set(Shortcut(keyCode: UInt32(e.keyCode), modifiers: mods))
                stop()
            }
            return nil
        }
    }

    private func stop() {
        recording = false
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        HotKeyManager.shared.registerAll()
    }

    private func set(_ s: Shortcut?) {
        current = s
        Settings.shared.setShortcut(s, for: command)
    }
}

struct HistorySettings: View {
    @StateObject private var m = SettingsModel()
    var body: some View {
        Form {
            Toggle("Keep a history of captures", isOn: $m.historyEnabled)
            Picker("Keep for", selection: $m.historyDays) {
                ForEach([1, 3, 7, 14, 30], id: \.self) { Text("\($0) day\($0 == 1 ? "" : "s")").tag($0) }
            }
            HStack {
                Button("Open History…") { HistoryWindowController.show() }
                Button("Clear History") { HistoryStore.shared.clear() }
            }
            Text("History stays on this Mac, in ~/Library/Application Support/Shotter/History. Text in each capture is recognized on-device so you can search it.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}
