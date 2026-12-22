import AppKit
import SwiftUI
import ServiceManagement
import ShotterCore

final class SettingsWindowController: NSWindowController, NSWindowDelegate {
    private static var shared: SettingsWindowController?

    static func show() {
        if shared == nil {
            // Classic preferences window: one toolbar button per pane (a
            // SwiftUI TabView in a plain window hides its tabs behind a »
            // overflow button on recent macOS).
            let tabs = NSTabViewController()
            tabs.tabStyle = .toolbar
            for pane in SettingsPane.allCases {
                let vc = NSHostingController(rootView: pane.view.padding(20).frame(width: 640, height: 560))
                vc.sizingOptions = [.preferredContentSize]
                vc.preferredContentSize = NSSize(width: 640, height: 560)
                vc.title = pane.title   // the window shows the pane's name
                let item = NSTabViewItem(viewController: vc)
                item.label = pane.title
                item.image = NSImage(systemSymbolName: pane.symbol, accessibilityDescription: pane.title)
                item.identifier = pane.rawValue
                tabs.addTabViewItem(item)
            }
            let win = NSWindow(contentViewController: tabs)
            win.styleMask = [.titled, .closable]
            win.toolbarStyle = .preference
            win.title = "Shotter Settings"
            win.isReleasedWhenClosed = false
            win.center()
            let c = SettingsWindowController(window: win)
            win.delegate = c
            shared = c
            AppPolicy.windowOpened()
        }
        shared?.showWindow(nil)
        NSApp.bringForward(shared?.window)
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
    @Published var actions: Set<AfterCaptureAction> { didSet { s.afterCaptureActions = actions } }
    @Published var fileNamePattern: String { didSet { s.fileNamePattern = fileNamePattern } }
    @Published var retinaSuffix: Bool { didSet { s.retinaSuffix = retinaSuffix } }
    @Published var corner: OverlayCorner { didSet { s.overlayCorner = corner } }
    @Published var overlaySize: OverlaySize { didSet { s.overlaySize = overlaySize } }
    @Published var overlayDisplay: OverlayDisplay { didSet { s.overlayDisplay = overlayDisplay } }
    @Published var autoClose: Int {
        didSet {
            s.overlayAutoCloseSeconds = autoClose
            // Thumbnails already on screen pick up the new duration.
            MainActor.assumeIsolated { QuickAccessController.shared.restartTimers() }
        }
    }
    @Published var autoCloseAction: OverlayCloseAction { didSet { s.overlayAutoCloseAction = autoCloseAction } }
    @Published var magnifier: Bool { didSet { s.showMagnifier = magnifier } }
    @Published var crosshair: Bool { didSet { s.showCrosshair = crosshair } }
    @Published var freeze: Bool { didSet { s.freezeScreen = freeze } }
    @Published var dim: Bool { didSet { s.dimScreen = dim } }
    @Published var retina: Bool { didSet { s.retinaOutput = retina } }
    @Published var windowStyle: WindowCaptureStyle { didSet { s.windowCaptureStyle = windowStyle } }
    @Published var windowBackground: Int { didSet { s.windowBackgroundGradient = windowBackground } }
    @Published var allDisplays: Bool { didSet { s.fullscreenAllDisplays = allDisplays } }
    @Published var autoScroll: Bool { didSet { s.scrollAutoScroll = autoScroll } }
    @Published var sound: Bool { didSet { s.playSound = sound } }
    @Published var hideIcons: Bool { didSet { s.hideDesktopIcons = hideIcons } }
    @Published var timer: Int { didSet { s.selfTimerSeconds = timer } }
    @Published var recFormat: RecordingFormat { didSet { s.recordingFormat = recFormat } }
    @Published var recFPS: Int { didSet { s.recordingFPS = recFPS } }
    @Published var recRetina: Bool { didSet { s.recordingRetina = recRetina } }
    @Published var recCursor: Bool { didSet { s.recordingCursor = recCursor } }
    @Published var recClicks: Bool { didSet { s.recordingClicks = recClicks } }
    @Published var recSound: Bool { didSet { s.recordingSystemAudio = recSound } }
    @Published var recMic: Bool { didSet { s.recordingMicrophone = recMic } }
    @Published var recCountdown: Int { didSet { s.recordingCountdown = recCountdown } }
    @Published var gifFPS: Int { didSet { s.gifFPS = gifFPS } }
    @Published var gifWidth: Int { didSet { s.gifWidth = gifWidth } }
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
        actions = s.afterCaptureActions
        fileNamePattern = s.fileNamePattern
        retinaSuffix = s.retinaSuffix
        corner = s.overlayCorner
        overlaySize = s.overlaySize
        overlayDisplay = s.overlayDisplay
        autoClose = s.overlayAutoCloseSeconds
        autoCloseAction = s.overlayAutoCloseAction
        magnifier = s.showMagnifier
        crosshair = s.showCrosshair
        freeze = s.freezeScreen
        dim = s.dimScreen
        retina = s.retinaOutput
        windowStyle = s.windowCaptureStyle
        windowBackground = s.windowBackgroundGradient
        allDisplays = s.fullscreenAllDisplays
        autoScroll = s.scrollAutoScroll
        sound = s.playSound
        hideIcons = s.hideDesktopIcons
        timer = s.selfTimerSeconds
        recFormat = s.recordingFormat
        recFPS = s.recordingFPS
        recRetina = s.recordingRetina
        recCursor = s.recordingCursor
        recClicks = s.recordingClicks
        recSound = s.recordingSystemAudio
        recMic = s.recordingMicrophone
        recCountdown = s.recordingCountdown
        gifFPS = s.gifFPS
        gifWidth = s.gifWidth
        historyEnabled = HistoryStore.shared.enabled
        historyDays = HistoryStore.shared.retentionDays
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }

    /// A checkbox per action. At least one stays on, so a capture always goes somewhere.
    func binding(for action: AfterCaptureAction) -> Binding<Bool> {
        Binding(get: { self.actions.contains(action) }, set: { on in
            var a = self.actions
            if on { a.insert(action) } else { a.remove(action) }
            if a.isEmpty { NSSound.beep(); return }
            self.actions = a
        })
    }

    var fileNamePreview: String {
        FileNaming.fileName(pattern: fileNamePattern, date: Date(), format: format, kind: CaptureKind.area.title,
                            scale: retina ? Int(NSScreen.main?.backingScaleFactor ?? 2) : 1, retinaSuffix: retinaSuffix)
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

enum SettingsPane: String, CaseIterable {
    case general, screenshots, recording, quickAccess, shortcuts, history, advanced

    var title: String {
        switch self {
        case .general: return "General"
        case .screenshots: return "Screenshots"
        case .recording: return "Recording"
        case .quickAccess: return "Quick Access"
        case .shortcuts: return "Shortcuts"
        case .history: return "History"
        case .advanced: return "Advanced"
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape"
        case .screenshots: return "camera.viewfinder"
        case .recording: return "record.circle"
        case .quickAccess: return "rectangle.on.rectangle"
        case .shortcuts: return "command"
        case .history: return "clock"
        case .advanced: return "slider.horizontal.3"
        }
    }

    var view: AnyView {
        switch self {
        case .general: return AnyView(GeneralSettings())
        case .screenshots: return AnyView(CaptureSettings())
        case .recording: return AnyView(RecordingSettings())
        case .quickAccess: return AnyView(QuickAccessSettings())
        case .shortcuts: return AnyView(ShortcutSettings())
        case .history: return AnyView(HistorySettings())
        case .advanced: return AnyView(AdvancedSettings())
        }
    }
}

struct GeneralSettings: View {
    @StateObject private var m = SettingsModel()
    var body: some View {
        Form {
            Section {
                Toggle("Launch Shotter at login", isOn: $m.launchAtLogin)
                Toggle("Play sounds", isOn: $m.sound)
            }
            Section("After capture") {
                ForEach(AfterCaptureAction.allCases, id: \.self) { a in
                    Toggle(a.title, isOn: m.binding(for: a))
                        .accessibilityIdentifier("after.\(a.rawValue)")
                }
            }
            Section("Export") {
                HStack {
                    Text("Save to")
                    Spacer()
                    Text((m.saveFolder as NSString).abbreviatingWithTildeInPath).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    Button("Choose…") { m.chooseFolder() }
                }
                Picker("File format", selection: $m.format) {
                    ForEach(ImageFormat.allCases.filter(Capture.canEncode), id: \.self) { Text($0.title).tag($0) }
                }
                if m.format.isLossy {
                    Slider(value: $m.jpegQuality, in: 0.5...1) { Text("Quality") }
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
                Toggle("Freeze screen while selecting", isOn: $m.freeze)
                Toggle("Dim screen while selecting", isOn: $m.dim)
                Toggle("Show magnifier", isOn: $m.magnifier)
                Toggle("Show crosshair", isOn: $m.crosshair)
            }
            Section("Window capture") {
                Picker("Style", selection: $m.windowStyle) {
                    ForEach(WindowCaptureStyle.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                if m.windowStyle == .background {
                    Picker("Background", selection: $m.windowBackground) {
                        ForEach(BackgroundSettings.gradients.indices, id: \.self) { Text(BackgroundSettings.gradients[$0].0).tag($0) }
                    }
                }
            }
            Section("Fullscreen") {
                Toggle("Capture all displays (one file each)", isOn: $m.allDisplays)
            }
            Section("Scrolling capture") {
                Toggle("Scroll automatically", isOn: $m.autoScroll)
                if !AXIsProcessTrusted() {
                    Text("Auto-scroll needs Accessibility access for Shotter in System Settings → Privacy & Security → Accessibility. Without it you scroll by hand.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            Section("Other") {
                Toggle("Hide desktop icons while capturing", isOn: $m.hideIcons)
                Picker("Self-timer", selection: $m.timer) {
                    ForEach([2, 3, 5, 10, 15], id: \.self) { Text("\($0) seconds").tag($0) }
                }
            }
            Section {
                Text("While selecting: drag for an area, click a window to capture it, Space to switch area and window (hold it while dragging to move), Shift for a square, Option to draw from the center, arrow keys to nudge (Shift: 10), Tab to switch displays, Return to capture the hovered window, Esc to cancel.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct RecordingSettings: View {
    @StateObject private var m = SettingsModel()
    var body: some View {
        Form {
            Section("Recording") {
                Picker("Record as", selection: $m.recFormat) {
                    ForEach(RecordingFormat.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Countdown", selection: $m.recCountdown) {
                    Text("Off").tag(0)
                    ForEach([3, 5, 10], id: \.self) { Text("\($0) seconds").tag($0) }
                }
                Toggle("Show the pointer", isOn: $m.recCursor)
                if #available(macOS 15.0, *) {
                    Toggle("Show mouse clicks", isOn: $m.recClicks).disabled(!m.recCursor)
                }
            }
            Section("Video") {
                Picker("Frames per second", selection: $m.recFPS) {
                    ForEach([15, 24, 30, 60], id: \.self) { Text("\($0)").tag($0) }
                }
                Toggle("Record at Retina resolution (2x)", isOn: $m.recRetina)
                Toggle("Record computer audio", isOn: $m.recSound)
                Toggle("Record microphone", isOn: $m.recMic)
            }
            Section("GIF") {
                Picker("Frames per second", selection: $m.gifFPS) {
                    ForEach([10, 15, 20, 25], id: \.self) { Text("\($0)").tag($0) }
                }
                Picker("Largest width", selection: $m.gifWidth) {
                    ForEach([480, 640, 800, 1200], id: \.self) { Text("\($0) pixels").tag($0) }
                    Text("As recorded").tag(0)
                }
            }
            Section {
                Text("Recordings are saved to your folder as soon as they end. Press the record shortcut again to stop.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct QuickAccessSettings: View {
    @StateObject private var m = SettingsModel()
    var body: some View {
        Form {
            Section("Overlay") {
                Picker("Position", selection: $m.corner) {
                    ForEach(OverlayCorner.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Size", selection: $m.overlaySize) {
                    ForEach(OverlaySize.allCases, id: \.self) { Text($0.title).tag($0) }
                }
                Picker("Show on", selection: $m.overlayDisplay) {
                    ForEach(OverlayDisplay.allCases, id: \.self) { Text($0.title).tag($0) }
                }
            }
            Section("Auto-close") {
                Picker("Close automatically", selection: $m.autoClose) {
                    ForEach(OverlayAutoClose.choices, id: \.self) { Text(OverlayAutoClose.title($0)).tag($0) }
                    Text("Never").tag(0)
                }
                Text("The timer pauses while the pointer is over a thumbnail and starts again when it leaves.")
                    .font(.callout).foregroundStyle(.secondary)
                if m.autoClose > 0 {
                    Picker("When closing", selection: $m.autoCloseAction) {
                        ForEach(OverlayCloseAction.allCases, id: \.self) { Text($0.title).tag($0) }
                    }
                }
            }
            Section {
                Text("Hover a thumbnail for Copy, Save, Annotate, Pin and more. Drag it into any app. Swipe it away to dismiss; Restore Recently Closed brings it back.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}

struct AdvancedSettings: View {
    @StateObject private var m = SettingsModel()
    var body: some View {
        Form {
            Section("File name") {
                TextField("Pattern", text: $m.fileNamePattern)
                    .font(.system(.body, design: .monospaced))
                Toggle("Add @2x to Retina captures", isOn: $m.retinaSuffix)
                LabeledContent("Example", value: m.fileNamePreview)
                Text("%Y year, %m month, %d day, %H hour, %M minute, %S second, %B month name, %A weekday, %k capture type, %n counter.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Reset Pattern") { m.fileNamePattern = FileNaming.defaultPattern }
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
