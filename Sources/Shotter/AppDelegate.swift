import AppKit
import ShotterCore

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    /// Another Shotter already running (say /Applications and a dev build):
    /// this one hands over what it was opened with and quits, so hotkeys and
    /// the menu bar icon never exist twice.
    private var runningInstance: NSRunningApplication?
    private var forwarded = false

    func applicationWillFinishLaunching(_ notification: Notification) {
        let me = ProcessInfo.processInfo.processIdentifier
        runningInstance = NSRunningApplication.runningApplications(withBundleIdentifier: Bundle.main.bundleIdentifier ?? "dev.shotter.Shotter")
            .first { $0.processIdentifier != me && !$0.isTerminated }
    }

    private func forward(_ urls: [URL]) {
        guard let other = runningInstance, let appURL = other.bundleURL else { return }
        forwarded = true
        let config = NSWorkspace.OpenConfiguration()
        config.activates = false
        NSWorkspace.shared.open(urls, withApplicationAt: appURL, configuration: config) { _, error in
            if let error { NSLog("shotter: couldn't hand over to the running instance: \(error)") }
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        if runningInstance != nil {
            NSLog("shotter: another instance is running (pid \(runningInstance!.processIdentifier)); handing over and quitting")
            if !forwarded, let settings = URL(string: "shotter://settings") { forward([settings]) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { NSApp.terminate(nil) }
            return
        }
        buildMainMenu()
        buildStatusItem()

        HotKeyManager.shared.onCommand = { cmd in
            MainActor.assumeIsolated { CaptureCoordinator.shared.run(cmd) }
        }
        HotKeyManager.shared.registerAll()
        NotificationCenter.default.addObserver(forName: .shortcutsChanged, object: nil, queue: .main) { _ in
            HotKeyManager.shared.registerAll()
        }
        NotificationCenter.default.addObserver(forName: .recordingChanged, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateStatusItem() }
        }
        _ = HistoryStore.shared

        if !Settings.shared.hasCompletedOnboarding || !ScreenCapturer.hasPermission {
            OnboardingWindowController.show()
        }
        // Lets scripts know launch finished and what state we're in.
        MainActor.assumeIsolated { StatusReport.write() }
        NSLog("shotter: ready")
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        if runningInstance != nil { forward(urls); return }
        for url in urls {
            if let cmd = URLCommand(url: url) {
                MainActor.assumeIsolated { CaptureCoordinator.shared.run(cmd.command, parameters: cmd.parameters) }
            } else if url.isFileURL, EditorProject.isProject(url) {
                MainActor.assumeIsolated { _ = AnnotateWindowController.openProject(at: url) }
            } else if url.isFileURL, let c = Capture.load(from: url) {
                MainActor.assumeIsolated { _ = AnnotateWindowController.open(c) }
            }
        }
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        // Opening the app again (from Finder or Spotlight) shows Settings,
        // like other menu bar apps.
        SettingsWindowController.show()
        return false
    }

    /// A recording in progress is saved before quitting.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        MainActor.assumeIsolated {
            guard let recording = RecordingController.current else { return .terminateNow }
            recording.finishBeforeQuitting { NSApp.reply(toApplicationShouldTerminate: true) }
            return .terminateLater
        }
    }

    // MARK: Menu bar icon

    /// While recording, the icon turns into a red dot with the time.
    @MainActor private func updateStatusItem() {
        guard let button = statusItem?.button else { return }
        let state = RecordingController.current?.state
        let active = state == .recording || state == .paused
        let symbol = active ? (state == .paused ? "pause.circle" : "record.circle.fill") : "camera.viewfinder"
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: active ? "Shotter, recording" : "Shotter")
        button.image?.isTemplate = true
        button.contentTintColor = state == .recording ? .systemRed : nil
        button.imagePosition = active ? .imageLeading : .imageOnly
        button.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
        button.title = active ? " " + RecordingMath.clock(RecordingController.current?.elapsed ?? 0) : ""
        statusItem.length = active ? NSStatusItem.variableLength : NSStatusItem.squareLength
    }

    private func buildStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        if let button = statusItem.button {
            button.image = NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "Shotter")
            button.image?.isTemplate = true
            button.setAccessibilityIdentifier("shotter.statusItem")
        }
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        func item(_ cmd: CaptureCommand) -> NSMenuItem {
            let i = ClosureMenuItem(title: cmd.title) {
                // Let the menu close before the screen freezes.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    MainActor.assumeIsolated { CaptureCoordinator.shared.run(cmd) }
                }
            }
            if let s = Settings.shared.shortcut(for: cmd) {
                let cocoa = cocoaModifiers(s.modifiers)
                if let key = keyEquivalent(for: s.keyCode) {
                    i.keyEquivalent = key
                    i.keyEquivalentModifierMask = cocoa
                }
            }
            i.setAccessibilityIdentifier("shotter.menu.\(cmd.rawValue)")
            return i
        }
        if let recording = MainActor.assumeIsolated({ RecordingController.current }) {
            let state = MainActor.assumeIsolated { recording.state }
            if state == .recording || state == .paused {
                menu.addItem(item(.stopRecording))
                let pause = item(.pauseRecording)
                pause.title = state == .paused ? "Resume Recording" : "Pause Recording"
                menu.addItem(pause)
                menu.addItem(ClosureMenuItem(title: "Restart Recording") { MainActor.assumeIsolated { recording.restart() } })
                menu.addItem(ClosureMenuItem(title: "Discard Recording") { MainActor.assumeIsolated { recording.discard() } })
                menu.addItem(.separator())
            }
        }
        // Ordered like CleanShot's menu: All-In-One first, then each mode.
        menu.addItem(item(.allInOne))
        menu.addItem(.separator())
        for c in [CaptureCommand.captureArea, .capturePrevious, .captureFullscreen, .captureWindow, .selfTimer, .scrollingCapture] {
            menu.addItem(item(c))
        }
        menu.addItem(.separator())
        if !MainActor.assumeIsolated({ RecordingController.isActive }) {
            for c in [CaptureCommand.recordArea, .recordWindow, .recordFullscreen] { menu.addItem(item(c)) }
            menu.addItem(.separator())
        }
        menu.addItem(item(.captureText))
        menu.addItem(item(.pickColor))
        menu.addItem(.separator())
        menu.addItem(item(.openAnnotate))
        menu.addItem(item(.annotateClipboard))
        menu.addItem(item(.pinLast))
        menu.addItem(.separator())
        menu.addItem(item(.history))
        let restore = item(.restoreRecent)
        restore.title = "Restore Recently Closed"
        restore.isEnabled = MainActor.assumeIsolated { !QuickAccessController.shared.recentlyClosed.isEmpty }
        menu.addItem(restore)
        if !PinWindow.all.isEmpty {
            menu.addItem(ClosureMenuItem(title: "Unlock Pinned Screenshots") { PinWindow.unlockAll() })
            menu.addItem(ClosureMenuItem(title: "Close All Pins") { PinWindow.closeAll() })
        }
        menu.addItem(.separator())
        let toggleIcons = item(.toggleDesktopIcons)
        toggleIcons.title = MainActor.assumeIsolated { DesktopIconHider.shared.pinnedHidden } ? "Show Desktop Icons" : "Hide Desktop Icons"
        menu.addItem(toggleIcons)
        let hide = ClosureMenuItem(title: "Hide Desktop Icons While Capturing") { Settings.shared.hideDesktopIcons.toggle() }
        hide.state = Settings.shared.hideDesktopIcons ? .on : .off
        menu.addItem(hide)
        menu.addItem(.separator())
        let settings = ClosureMenuItem(title: "Settings…", keyEquivalent: ",") { SettingsWindowController.show() }
        menu.addItem(settings)
        if !HotKeyManager.shared.failed.isEmpty || !ScreenCapturer.hasPermission {
            menu.addItem(ClosureMenuItem(title: "Finish Setup…") { OnboardingWindowController.show() })
        }
        menu.addItem(ClosureMenuItem(title: "Quit Shotter", keyEquivalent: "q") { NSApp.terminate(nil) })
    }

    private func cocoaModifiers(_ carbon: UInt32) -> NSEvent.ModifierFlags {
        var f: NSEvent.ModifierFlags = []
        if carbon & Shortcut.cmd != 0 { f.insert(.command) }
        if carbon & Shortcut.shift != 0 { f.insert(.shift) }
        if carbon & Shortcut.option != 0 { f.insert(.option) }
        if carbon & Shortcut.control != 0 { f.insert(.control) }
        return f
    }

    private func keyEquivalent(for code: UInt32) -> String? {
        let name = Shortcut.keyName(code)
        return name.count == 1 ? name.lowercased() : nil
    }

    // MARK: Main menu (shown while an editor or settings window is open)

    private func buildMainMenu() {
        let main = NSMenu()

        let appItem = NSMenuItem()
        let appMenu = NSMenu()
        appMenu.addItem(withTitle: "About Shotter", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: "")
        appMenu.addItem(.separator())
        appMenu.addItem(ClosureMenuItem(title: "Settings…", keyEquivalent: ",") { SettingsWindowController.show() })
        appMenu.addItem(.separator())
        appMenu.addItem(withTitle: "Hide Shotter", action: #selector(NSApplication.hide(_:)), keyEquivalent: "h")
        appMenu.addItem(withTitle: "Quit Shotter", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        appItem.submenu = appMenu
        main.addItem(appItem)

        let fileItem = NSMenuItem()
        let file = NSMenu(title: "File")
        file.addItem(withTitle: "Open Image…", action: #selector(openImage(_:)), keyEquivalent: "o")
        file.addItem(withTitle: "Add Image From File…", action: #selector(AnnotateWindowController.addImageFromFile(_:)), keyEquivalent: "i")
        file.addItem(.separator())
        file.addItem(withTitle: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w")
        file.addItem(withTitle: "Save As…", action: #selector(AnnotateWindowController.saveDocumentAs(_:)), keyEquivalent: "s")
        let quick = NSMenuItem(title: "Save to Folder", action: #selector(AnnotateWindowController.quickSave(_:)), keyEquivalent: "s")
        quick.keyEquivalentModifierMask = [.command, .option]
        file.addItem(quick)
        let project = NSMenuItem(title: "Save as Project…", action: #selector(AnnotateWindowController.saveProject(_:)), keyEquivalent: "s")
        project.keyEquivalentModifierMask = [.command, .option, .shift]
        file.addItem(project)
        fileItem.submenu = file
        main.addItem(fileItem)

        let editItem = NSMenuItem()
        let edit = NSMenu(title: "Edit")
        edit.addItem(withTitle: "Undo", action: #selector(AnnotateWindowController.undo(_:)), keyEquivalent: "z")
        let redo = NSMenuItem(title: "Redo", action: #selector(AnnotateWindowController.redo(_:)), keyEquivalent: "z")
        redo.keyEquivalentModifierMask = [.command, .shift]
        edit.addItem(redo)
        edit.addItem(.separator())
        edit.addItem(withTitle: "Cut", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "Copy", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "Paste", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "Duplicate", action: #selector(AnnotateWindowController.duplicate(_:)), keyEquivalent: "d")
        edit.addItem(withTitle: "Select All", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        editItem.submenu = edit
        main.addItem(editItem)

        let imageItem = NSMenuItem()
        let image = NSMenu(title: "Image")
        image.addItem(withTitle: "Rotate Right", action: #selector(AnnotateWindowController.rotateRight(_:)), keyEquivalent: "r")
        let rl = NSMenuItem(title: "Rotate Left", action: #selector(AnnotateWindowController.rotateLeft(_:)), keyEquivalent: "r")
        rl.keyEquivalentModifierMask = [.command, .shift]
        image.addItem(rl)
        image.addItem(withTitle: "Flip Horizontal", action: #selector(AnnotateWindowController.flipHorizontal(_:)), keyEquivalent: "")
        image.addItem(withTitle: "Flip Vertical", action: #selector(AnnotateWindowController.flipVertical(_:)), keyEquivalent: "")
        let resize = NSMenuItem(title: "Resize Image…", action: #selector(AnnotateWindowController.resizeImage(_:)), keyEquivalent: "r")
        resize.keyEquivalentModifierMask = [.command, .option]
        image.addItem(resize)
        let crop = ClosureMenuItem(title: "Crop", keyEquivalent: "k") { MainActor.assumeIsolated { AnnotateWindowController.front?.setTool(.crop) } }
        image.addItem(crop)
        image.addItem(.separator())
        let ocr = NSMenuItem(title: "Copy Text in Image", action: #selector(AnnotateWindowController.copyText(_:)), keyEquivalent: "t")
        ocr.keyEquivalentModifierMask = [.command, .shift]
        image.addItem(ocr)
        image.addItem(withTitle: "Pin to Screen", action: #selector(AnnotateWindowController.pinImage(_:)), keyEquivalent: "p")
        imageItem.submenu = image
        main.addItem(imageItem)

        let viewItem = NSMenuItem()
        let view = NSMenu(title: "View")
        view.addItem(withTitle: "Zoom In", action: #selector(AnnotateWindowController.zoomIn(_:)), keyEquivalent: "+")
        view.addItem(withTitle: "Zoom Out", action: #selector(AnnotateWindowController.zoomOut(_:)), keyEquivalent: "-")
        view.addItem(withTitle: "Zoom to Fit", action: #selector(AnnotateWindowController.zoomToFit(_:)), keyEquivalent: "0")
        view.addItem(withTitle: "Actual Size", action: #selector(AnnotateWindowController.zoomToActualSize(_:)), keyEquivalent: "1")
        viewItem.submenu = view
        main.addItem(viewItem)

        let windowItem = NSMenuItem()
        let window = NSMenu(title: "Window")
        window.addItem(withTitle: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m")
        windowItem.submenu = window
        main.addItem(windowItem)
        NSApp.windowsMenu = window

        NSApp.mainMenu = main
    }

    @objc private func openImage(_ sender: Any?) {
        MainActor.assumeIsolated { CaptureCoordinator.shared.openImageForAnnotation() }
    }
}

/// Shotter lives in the menu bar (no Dock icon) but becomes a regular app
/// while an editor, history or settings window is open, so it gets a menu
/// bar, ⌘-Tab and normal window focus.
enum AppPolicy {
    private static var count = 0
    static func windowOpened() {
        count += 1
        if NSApp.activationPolicy() != .regular { NSApp.setActivationPolicy(.regular) }
    }
    static func windowClosed() {
        count = max(0, count - 1)
        if count == 0 {
            DispatchQueue.main.async {
                if count == 0 { NSApp.setActivationPolicy(.accessory) }
            }
        }
    }
}
