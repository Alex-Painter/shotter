import AppKit
import ShotterCore

/// Runs every capture command and hands the result to the user's chosen
/// after-capture action.
@MainActor
final class CaptureCoordinator {
    static let shared = CaptureCoordinator()

    private(set) var lastCapture: Capture?
    private var busy = false

    func run(_ cmd: CaptureCommand, parameters: [String: String] = [:]) {
        switch cmd {
        case .captureArea: Task { await captureArea(mode: .area) }
        case .captureWindow: Task { await captureArea(mode: .window) }
        case .captureFullscreen: Task { await captureFullscreen() }
        case .capturePrevious: Task { await capturePrevious() }
        case .captureText: Task { await captureArea(mode: .text) }
        case .selfTimer:
            let secs = Int(parameters["seconds"] ?? "") ?? UserDefaults.standard.object(forKey: "SelfTimerSeconds") as? Int ?? 5
            Task { await selfTimer(seconds: secs) }
        case .openAnnotate:
            if let path = parameters["path"], let c = Capture.load(from: URL(fileURLWithPath: (path as NSString).expandingTildeInPath)) {
                AnnotateWindowController.open(c)
            } else if let path = parameters["path"] {
                Toast.show("Couldn't open image", detail: path)
            } else {
                openImageForAnnotation()
            }
        case .pinLast:
            if let c = QuickAccessController.shared.newest ?? lastCapture { PinWindow.pin(c) } else { NSSound.beep() }
        case .history:
            HistoryWindowController.show()
        case .settings:
            SettingsWindowController.show()
        case .status:
            StatusReport.write(to: parameters["path"])
        }
    }

    // MARK: Permission

    private func ensurePermission() -> Bool {
        if ScreenCapturer.hasPermission { return true }
        CGRequestScreenCaptureAccess()
        OnboardingWindowController.show()
        return false
    }

    // MARK: Captures

    func captureArea(mode: SelectionMode) async {
        guard !busy, !SelectionOverlay.isActive, ensurePermission() else { return }
        busy = true
        defer { busy = false }
        let snaps: [DisplaySnapshot]
        do { snaps = try await snapshotWithIconsHidden() } catch { report(error); return }
        guard let result = await SelectionOverlay.present(snapshots: snaps, mode: mode) else { return }

        switch result {
        case .area(let snap, let rect):
            Settings.shared.previousArea = (snap.displayID, rect.offsetBy(dx: snap.globalFrame.minX, dy: snap.globalFrame.minY))
            guard let image = crop(snap, rect) else { return }
            if mode == .text {
                TextRecognizer.recognizeAndCopy(image)
                return
            }
            deliver(Capture(image: outputScaled(image, scale: snap.scale), scale: outputScale(snap.scale), kind: .area))
        case .window(let snap, let info, let rect):
            do {
                let (img, scale) = try await ScreenCapturer.captureWindow(id: info.windowID, shadow: Settings.shared.windowShadow)
                deliver(Capture(image: outputScaled(img, scale: scale), scale: outputScale(scale), kind: .window))
            } catch {
                // Fall back to the frozen pixels under the window.
                guard let image = crop(snap, rect) else { report(error); return }
                deliver(Capture(image: outputScaled(image, scale: snap.scale), scale: outputScale(snap.scale), kind: .window))
            }
        }
    }

    /// Area selection used by the editor's "Add new screenshot" (no after-capture action).
    func captureAreaForEditor() async -> Capture? {
        guard !busy, !SelectionOverlay.isActive, ensurePermission() else { return nil }
        busy = true
        defer { busy = false }
        guard let snaps = try? await ScreenCapturer.snapshotAllDisplays(),
              let result = await SelectionOverlay.present(snapshots: snaps, mode: .area) else { return nil }
        switch result {
        case .area(let snap, let rect), .window(let snap, _, let rect):
            guard let img = crop(snap, rect) else { return nil }
            return Capture(image: img, scale: snap.scale, kind: .area)
        }
    }

    func captureFullscreen() async {
        guard !busy, ensurePermission() else { return }
        busy = true
        defer { busy = false }
        do {
            let snaps = try await snapshotWithIconsHidden()
            let mouse = NSEvent.mouseLocation
            guard let snap = snaps.first(where: { $0.screen.frame.contains(mouse) }) ?? snaps.first else { return }
            deliver(Capture(image: outputScaled(snap.image, scale: snap.scale), scale: outputScale(snap.scale), kind: .fullscreen))
        } catch { report(error) }
    }

    func capturePrevious() async {
        guard let prev = Settings.shared.previousArea else {
            Toast.show("No previous area yet", detail: "Capture an area first.")
            return
        }
        guard !busy, ensurePermission() else { return }
        busy = true
        defer { busy = false }
        do {
            let snaps = try await snapshotWithIconsHidden()
            guard let snap = snaps.first(where: { $0.displayID == prev.displayID }) ?? snaps.first(where: { $0.globalFrame.intersects(prev.rect) }) else {
                Toast.show("That display isn't connected")
                return
            }
            let local = prev.rect.offsetBy(dx: -snap.globalFrame.minX, dy: -snap.globalFrame.minY)
            guard let img = crop(snap, local) else { return }
            deliver(Capture(image: outputScaled(img, scale: snap.scale), scale: outputScale(snap.scale), kind: .previous))
        } catch { report(error) }
    }

    func selfTimer(seconds: Int) async {
        guard ensurePermission() else { return }
        await Countdown.run(seconds: seconds)
        // The screen freezes now, with whatever menus or hover states you opened.
        await captureArea(mode: .area)
    }

    func openImageForAnnotation() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url, let c = Capture.load(from: url) else { return }
        AnnotateWindowController.open(c)
    }

    // MARK: Helpers

    private func snapshotWithIconsHidden() async throws -> [DisplaySnapshot] {
        guard Settings.shared.hideDesktopIcons else { return try await ScreenCapturer.snapshotAllDisplays() }
        let ids = DesktopIconHider.shared.show()
        defer { DesktopIconHider.shared.hide() }
        try await Task.sleep(nanoseconds: 120_000_000) // let the cover draw
        return try await ScreenCapturer.snapshotAllDisplays(includingOwnWindows: ids)
    }

    private func crop(_ snap: DisplaySnapshot, _ rect: CGRect) -> CGImage? {
        let px = SelectionGeometry.pixelRect(rect, scale: snap.scale,
                                             imageSize: CGSize(width: snap.image.width, height: snap.image.height))
        guard px.width >= 1, px.height >= 1 else { return nil }
        return snap.image.cropping(to: px)
    }

    private func outputScale(_ s: CGFloat) -> CGFloat { Settings.shared.retinaOutput ? s : 1 }
    private func outputScaled(_ img: CGImage, scale: CGFloat) -> CGImage {
        Settings.shared.retinaOutput || scale <= 1 ? img : img.scaled(by: 1 / scale)
    }

    private func report(_ error: Error) {
        if case CaptureError.noPermission = error { OnboardingWindowController.show(); return }
        Toast.show("Capture failed", detail: error.localizedDescription)
        NSLog("shotter: capture failed: \(error)")
    }

    func deliver(_ capture: Capture) {
        lastCapture = capture
        if Settings.shared.playSound { Shutter.play() }
        if Settings.shared.alsoCopyToClipboard { capture.copyToClipboard() }
        switch Settings.shared.afterCapture {
        case .showOverlay:
            QuickAccessController.shared.show(capture)
        case .copy:
            capture.copyToClipboard()
            Toast.show("Copied to clipboard")
        case .save:
            if let url = capture.saveToFolder() { Toast.show("Saved", detail: url.lastPathComponent) }
        case .annotate:
            AnnotateWindowController.open(capture)
        case .pin:
            PinWindow.pin(capture)
        }
        HistoryStore.shared.record(capture)
    }
}

/// The capture sound macOS itself uses, if it's there.
enum Shutter {
    private static let sound: NSSound? = {
        let paths = [
            "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif",
            "/System/Library/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif",
        ]
        for p in paths where FileManager.default.fileExists(atPath: p) { return NSSound(contentsOfFile: p, byReference: true) }
        return NSSound(named: "Tink")
    }()
    static func play() { sound?.stop(); sound?.play() }
}

/// Big countdown in the middle of the screen for the self-timer.
@MainActor
enum Countdown {
    static func run(seconds: Int) async {
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
        let size: CGFloat = 120
        let panel = NSPanel(contentRect: NSRect(x: screen.frame.midX - size / 2, y: screen.frame.midY - size / 2, width: size, height: size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.level = .statusBar
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.ignoresMouseEvents = true
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let bg = NSVisualEffectView(frame: NSRect(x: 0, y: 0, width: size, height: size))
        bg.material = .hudWindow
        bg.state = .active
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 24
        let label = NSTextField(labelWithString: "")
        label.font = .monospacedDigitSystemFont(ofSize: 64, weight: .bold)
        label.textColor = .white
        label.alignment = .center
        label.frame = NSRect(x: 0, y: 20, width: size, height: 80)
        bg.addSubview(label)
        panel.contentView = bg
        panel.orderFrontRegardless()
        for n in stride(from: seconds, to: 0, by: -1) {
            label.stringValue = "\(n)"
            try? await Task.sleep(nanoseconds: 1_000_000_000)
        }
        panel.orderOut(nil)
        try? await Task.sleep(nanoseconds: 60_000_000)
    }
}

/// Covers desktop icons with the wallpaper while capturing.
@MainActor
final class DesktopIconHider {
    static let shared = DesktopIconHider()
    private var windows: [NSWindow] = []

    /// Returns the window numbers so the capture can include them.
    func show() -> [CGWindowID] {
        hide()
        for screen in NSScreen.screens {
            let w = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.setFrame(screen.frame, display: false)
            w.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
            w.collectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
            w.ignoresMouseEvents = true
            w.isReleasedWhenClosed = false
            let iv = NSImageView(frame: NSRect(origin: .zero, size: screen.frame.size))
            iv.imageScaling = .scaleAxesIndependently
            if let url = NSWorkspace.shared.desktopImageURL(for: screen), let img = NSImage(contentsOf: url) {
                iv.image = img.aspectFilled(to: screen.frame.size)
            }
            w.contentView = iv
            w.backgroundColor = .black
            w.orderFrontRegardless()
            windows.append(w)
        }
        return windows.map { CGWindowID($0.windowNumber) }
    }

    func hide() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
    }
}

extension NSImage {
    func aspectFilled(to target: NSSize) -> NSImage {
        let k = max(target.width / size.width, target.height / size.height)
        let w = size.width * k, h = size.height * k
        let out = NSImage(size: target)
        out.lockFocus()
        draw(in: NSRect(x: (target.width - w) / 2, y: (target.height - h) / 2, width: w, height: h))
        out.unlockFocus()
        return out
    }
}
