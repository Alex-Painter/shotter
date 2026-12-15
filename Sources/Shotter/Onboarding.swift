import AppKit
import SwiftUI
import ServiceManagement

/// First run: Screen Recording permission, taking over ⇧⌘3/4/5, login item.
final class OnboardingWindowController: NSWindowController, NSWindowDelegate {
    private static var shared: OnboardingWindowController?

    static func show() {
        if shared == nil {
            let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 560, height: 520),
                               styleMask: [.titled, .closable], backing: .buffered, defer: false)
            win.title = "Welcome to Shotter"
            win.isReleasedWhenClosed = false
            win.contentView = NSHostingView(rootView: OnboardingView())
            win.center()
            let c = OnboardingWindowController(window: win)
            win.delegate = c
            shared = c
            AppPolicy.windowOpened()
        }
        shared?.showWindow(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    static func close() { shared?.window?.close() }

    func windowWillClose(_ notification: Notification) {
        OnboardingWindowController.shared = nil
        AppPolicy.windowClosed()
    }
}

struct OnboardingView: View {
    @State private var hasPermission = ScreenCapturer.hasPermission
    @State private var failedShortcuts = HotKeyManager.shared.failed.count
    @State private var shortcutsOff = SystemScreenshotShortcuts.areDisabled
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var message: String?
    private let timer = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 12) {
                Image(systemName: "camera.viewfinder").font(.system(size: 36))
                VStack(alignment: .leading) {
                    Text("Shotter").font(.title.bold())
                    Text("Screenshots from the menu bar. Three quick steps.").foregroundStyle(.secondary)
                }
            }
            step(1, "Allow Screen Recording", done: hasPermission,
                 detail: "macOS asks once. Turn Shotter on in System Settings → Privacy & Security → Screen & System Audio Recording, then relaunch Shotter.") {
                HStack {
                    Button("Grant Access") { CGRequestScreenCaptureAccess(); openPrivacy() }
                    Button("Relaunch Shotter") { relaunch() }
                }
            }
            step(2, "Use ⇧⌘3, ⇧⌘4 and ⇧⌘5 for Shotter", done: shortcutsOff && failedShortcuts == 0,
                 detail: "Turn off the built-in screenshot shortcuts so Shotter can use them. You can change Shotter's shortcuts in Settings.") {
                HStack {
                    Button("Turn Off macOS Shortcuts") {
                        message = SystemScreenshotShortcuts.disable()
                        shortcutsOff = SystemScreenshotShortcuts.areDisabled
                        HotKeyManager.shared.registerAll()
                        failedShortcuts = HotKeyManager.shared.failed.count
                    }
                    Button("Open Keyboard Settings") {
                        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension")!)
                    }
                }
            }
            step(3, "Start at login", done: launchAtLogin, detail: "Keep Shotter ready in the menu bar.") {
                Toggle("Launch Shotter at login", isOn: Binding(get: { launchAtLogin }, set: { on in
                    do { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
                    catch { message = error.localizedDescription }
                    launchAtLogin = SMAppService.mainApp.status == .enabled
                }))
            }
            if let message { Text(message).font(.callout).foregroundStyle(.secondary) }
            Spacer()
            HStack {
                Text("Try it: press ⇧⌘4 and drag.").foregroundStyle(.secondary)
                Spacer()
                Button("Done") {
                    Settings.shared.hasCompletedOnboarding = true
                    OnboardingWindowController.close()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(24)
        .frame(width: 560, height: 520)
        .onReceive(timer) { _ in
            hasPermission = ScreenCapturer.hasPermission
            shortcutsOff = SystemScreenshotShortcuts.areDisabled
        }
    }

    @ViewBuilder
    private func step<Content: View>(_ n: Int, _ title: String, done: Bool, detail: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(alignment: .top, spacing: 12) {
            ZStack {
                Circle().fill(done ? Color.green : Color.accentColor).frame(width: 26, height: 26)
                if done { Image(systemName: "checkmark").foregroundColor(.white).font(.system(size: 12, weight: .bold)) }
                else { Text("\(n)").foregroundColor(.white).font(.system(size: 13, weight: .bold)) }
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title).font(.headline)
                Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                content()
            }
        }
    }

    private func openPrivacy() {
        NSWorkspace.shared.open(URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")!)
    }

    private func relaunch() {
        let path = Bundle.main.bundlePath
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "sleep 0.7; /usr/bin/open \"\(path)\""]
        try? task.run()
        NSApp.terminate(nil)
    }
}

/// The macOS screenshot shortcuts live in com.apple.symbolichotkeys:
/// 28 ⇧⌘3 (save), 29 ⌃⇧⌘3 (copy), 30 ⇧⌘4 (save), 31 ⌃⇧⌘4 (copy), 184 ⇧⌘5.
enum SystemScreenshotShortcuts {
    static let ids = [28, 29, 30, 31, 184]

    static var areDisabled: Bool {
        guard let d = UserDefaults(suiteName: "com.apple.symbolichotkeys"),
              let all = d.dictionary(forKey: "AppleSymbolicHotKeys") else { return false }
        return [28, 30, 184].allSatisfy { id in
            guard let entry = all["\(id)"] as? [String: Any] else { return false }
            return (entry["enabled"] as? Bool) == false || (entry["enabled"] as? Int) == 0
        }
    }

    /// Turns them off with `defaults` and asks the system to reload. Returns
    /// a note for the user.
    @discardableResult
    static func disable() -> String {
        for id in ids {
            run("/usr/bin/defaults", ["write", "com.apple.symbolichotkeys", "AppleSymbolicHotKeys", "-dict-add", "\(id)",
                                      "<dict><key>enabled</key><false/></dict>"])
        }
        let activate = "/System/Library/PrivateFrameworks/SystemAdministration.framework/Resources/activateSettings"
        if FileManager.default.isExecutableFile(atPath: activate) { run(activate, ["-u"]) }
        return areDisabled
            ? "macOS screenshot shortcuts are off. If ⇧⌘4 still opens the macOS tool, log out and back in once."
            : "Couldn't change it automatically. Use Open Keyboard Settings and untick the Screenshots shortcuts."
    }

    private static func run(_ path: String, _ args: [String]) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = args
        try? p.run()
        p.waitUntilExit()
    }
}
