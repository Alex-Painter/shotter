import AppKit
import ShotterCore

/// Runs every capture command and hands the result to the user's chosen
/// after-capture actions.
@MainActor
final class CaptureCoordinator {
    static let shared = CaptureCoordinator()

    private(set) var lastCapture: Capture?
    private(set) var lastRecording: Capture?
    private var busy = false

    /// After-capture actions for the capture in progress, when a URL asked
    /// for specific ones (`action=copy,save`).
    private var actionOverride: Set<AfterCaptureAction>?

    func run(_ cmd: CaptureCommand, parameters: [String: String] = [:]) {
        if cmd != .status { actionOverride = parameters["action"].map { list in
            Set(list.split(separator: ",").compactMap { name -> AfterCaptureAction? in
                switch name.lowercased() {
                case "overlay", "quickaccess", "showoverlay": return .showOverlay
                case "copy": return .copy
                case "save": return .save
                case "annotate": return .annotate
                case "pin": return .pin
                default: return nil
                }
            })
        }.flatMap { $0.isEmpty ? nil : $0 } }
        // A rectangle in the URL captures it directly, without the overlay:
        // shotter://capture-area?x=100&y=100&width=640&height=400[&display=2]
        if [.captureArea, .captureText, .scrollingCapture, .allInOne, .recordArea].contains(cmd), let rect = Self.rect(from: parameters) {
            let display = Int(parameters["display"] ?? "") ?? 1
            if cmd == .recordArea, RecordingController.isActive { NSSound.beep(); return }
            let intent: AreaIntent = cmd == .captureText ? .text : cmd == .scrollingCapture ? .scrolling : cmd == .recordArea ? .record : .capture
            let start = parameters["start"].map { $0 == "1" || $0 == "true" } ?? false
            let auto = parameters["autoscroll"].map { $0 == "1" || $0 == "true" }
            Task { await captureRect(rect, display: display, intent: intent, autoScroll: auto, startRecording: start) }
            return
        }
        switch cmd {
        case .captureArea: Task { await captureArea(mode: .area) }
        case .captureWindow: Task { await captureArea(mode: .window) }
        case .captureFullscreen: Task { await captureFullscreen() }
        case .capturePrevious: Task { await capturePrevious() }
        case .captureText: Task { await captureArea(mode: .text) }
        case .scrollingCapture: Task { await captureArea(mode: .scrolling) }
        case .allInOne: Task { await captureArea(mode: .allInOne) }
        case .recordArea: record(.area)
        case .recordWindow: record(.window)
        case .recordFullscreen: record(nil)
        case .pauseRecording:
            if let r = RecordingController.current { r.togglePause() } else { NSSound.beep() }
        case .stopRecording:
            if let r = RecordingController.current, r.state != .preparing { r.primaryAction() } else { NSSound.beep() }
        case .selfTimer:
            let secs = Int(parameters["seconds"] ?? "") ?? Settings.shared.selfTimerSeconds
            Task { await selfTimer(seconds: secs) }
        case .openAnnotate:
            if let path = parameters["path"], EditorProject.isProject(URL(fileURLWithPath: path)) {
                AnnotateWindowController.openProject(at: URL(fileURLWithPath: (path as NSString).expandingTildeInPath))
            } else if let path = parameters["path"], let c = Capture.load(from: URL(fileURLWithPath: (path as NSString).expandingTildeInPath)) {
                AnnotateWindowController.open(c)
            } else if let path = parameters["path"] {
                Toast.show("Couldn't open image", detail: path)
            } else {
                openImageForAnnotation()
            }
        case .annotateClipboard:
            annotateClipboard()
        case .pinLast:
            if let c = QuickAccessController.shared.newest ?? lastCapture { PinWindow.pin(c) } else { NSSound.beep() }
        case .unlockPins:
            PinWindow.unlockAll()
        case .history:
            HistoryWindowController.show()
        case .settings:
            SettingsWindowController.show()
        case .toggleDesktopIcons:
            DesktopIconHider.shared.toggle()
        case .restoreRecent:
            QuickAccessController.shared.restoreRecentlyClosed()
        case .pickColor:
            ColorPicker.pickToClipboard()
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
        guard !busy, !SelectionOverlay.isActive, !ScrollingCaptureController.isActive, ensurePermission() else { return }
        busy = true
        defer { busy = false }
        let frozen = Settings.shared.freezeScreen
        let snaps: [DisplaySnapshot]
        do { snaps = try await snapshotWithIconsHidden() } catch { report(error); return }
        let initial = mode == .allInOne ? Settings.shared.previousArea : nil
        guard let result = await SelectionOverlay.present(snapshots: snaps, mode: mode, frozen: frozen, initial: initial) else { return }

        switch result {
        case .area(let snap, let rect, let intent):
            let global = rect.offsetBy(dx: snap.globalFrame.minX, dy: snap.globalFrame.minY)
            Settings.shared.previousArea = (snap.displayID, global)
            if intent == .record {
                RecordingController.prepare(.area(displayID: snap.displayID, rect: global.integral), actions: takeActionOverride())
                return
            }
            if intent == .scrolling {
                ScrollingCaptureController.start(displayID: snap.displayID, globalRect: global, scale: snap.scale)
                return
            }
            // Without a frozen screen, capture what's there now that the overlay is gone.
            let source = frozen ? snap : ((try? await liveSnapshot(of: snap)) ?? snap)
            guard let image = crop(source, rect) else { return }
            if intent == .text {
                TextRecognizer.recognizeAndCopy(image)
                return
            }
            let c = Capture(image: outputScaled(image, scale: source.scale), scale: outputScale(source.scale), kind: .area)
            c.screenRect = SelectionGeometry.integral(rect).offsetBy(dx: snap.globalFrame.minX, dy: snap.globalFrame.minY)
            deliver(c)
        case .window(let snap, let info, let rect):
            do {
                let style = Settings.shared.windowCaptureStyle
                var (img, scale) = try await ScreenCapturer.captureWindow(id: info.windowID, shadow: style == .shadow)
                if style == .background, let framed = WindowBackground.apply(to: img, scale: scale) { img = framed }
                deliver(Capture(image: outputScaled(img, scale: scale), scale: outputScale(scale), kind: .window))
            } catch {
                // Fall back to the pixels under the window.
                guard let image = crop(snap, rect) else { report(error); return }
                deliver(Capture(image: outputScaled(image, scale: snap.scale), scale: outputScale(snap.scale), kind: .window))
            }
        }
    }

    // MARK: Recording

    /// Pick what to record, then show the recording bar. `mode` nil means the
    /// display with the pointer. Any record shortcut also starts a recording
    /// that is ready, or stops the one that is running.
    private func record(_ mode: SelectionMode?) {
        if let r = RecordingController.current { r.primaryAction(); return }
        Task { await pickAndRecord(mode) }
    }

    private func pickAndRecord(_ mode: SelectionMode?) async {
        guard !busy, !SelectionOverlay.isActive, !ScrollingCaptureController.isActive, ensurePermission() else { return }
        busy = true
        defer { busy = false }
        let actions = takeActionOverride()
        guard let mode else {
            let mouse = NSEvent.mouseLocation
            guard let screen = NSScreen.screens.first(where: { $0.frame.contains(mouse) }) ?? NSScreen.main else { return }
            RecordingController.prepare(.display(ScreenCapturer.displayID(of: screen)), actions: actions)
            return
        }
        let snaps: [DisplaySnapshot]
        do { snaps = try await ScreenCapturer.snapshotAllDisplays() } catch { report(error); return }
        // The screen stays live while selecting: a recording shows what
        // happens next, not the moment the shortcut was pressed.
        guard let result = await SelectionOverlay.present(snapshots: snaps, mode: mode, frozen: false) else { return }
        switch result {
        case .area(let snap, let rect, _):
            let global = SelectionGeometry.integral(rect).offsetBy(dx: snap.globalFrame.minX, dy: snap.globalFrame.minY)
            RecordingController.prepare(.area(displayID: snap.displayID, rect: global), actions: actions)
        case .window(_, let info, _):
            RecordingController.prepare(.window(info), actions: actions)
        }
    }

    private func takeActionOverride() -> Set<AfterCaptureAction>? {
        defer { actionOverride = nil }
        return actionOverride
    }

    /// A finished recording is always in the save folder already, so closing
    /// its thumbnail never loses it. Annotate and pin don't apply to video.
    func deliverRecording(_ capture: Capture, actions override: Set<AfterCaptureAction>?) {
        lastRecording = capture
        let actions = override ?? Settings.shared.afterCaptureActions
        if actions.contains(.copy) { capture.copyToClipboard() }
        if actions.contains(.showOverlay) || actions.isDisjoint(with: [.copy, .save]) {
            QuickAccessController.shared.show(capture)
        } else {
            Toast.show(actions.contains(.copy) ? "Recording saved and copied" : "Recording saved", detail: capture.savedURL?.lastPathComponent)
        }
    }

    private static func rect(from p: [String: String]) -> CGRect? {
        guard let x = Double(p["x"] ?? ""), let y = Double(p["y"] ?? ""),
              let w = Double(p["width"] ?? ""), let h = Double(p["height"] ?? ""), w >= 1, h >= 1 else { return nil }
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Capture a rectangle given in points from the top-left of display
    /// `display` (1 is the main display, then left to right).
    func captureRect(_ rect: CGRect, display: Int, intent: AreaIntent, autoScroll: Bool?, startRecording: Bool = false) async {
        guard !busy, !SelectionOverlay.isActive, !ScrollingCaptureController.isActive, ensurePermission() else { return }
        busy = true
        defer { busy = false }
        let snaps: [DisplaySnapshot]
        do { snaps = try await snapshotWithIconsHidden() } catch { report(error); return }
        let main = CGMainDisplayID()
        let ordered = snaps.sorted { a, b in
            if (a.displayID == main) != (b.displayID == main) { return a.displayID == main }
            return a.globalFrame.minX < b.globalFrame.minX
        }
        guard (1...ordered.count).contains(display) else { Toast.show("No display \(display)"); return }
        let snap = ordered[display - 1]
        let local = rect.intersection(CGRect(origin: .zero, size: snap.globalFrame.size))
        guard local.width >= 1, local.height >= 1 else { Toast.show("That area is off the screen"); return }
        let global = local.offsetBy(dx: snap.globalFrame.minX, dy: snap.globalFrame.minY)
        Settings.shared.previousArea = (snap.displayID, global)
        switch intent {
        case .scrolling:
            ScrollingCaptureController.start(displayID: snap.displayID, globalRect: global, scale: snap.scale, autoStart: autoScroll)
        case .record:
            RecordingController.prepare(.area(displayID: snap.displayID, rect: global), actions: takeActionOverride(), startNow: startRecording)
        case .text:
            if let image = crop(snap, local) { TextRecognizer.recognizeAndCopy(image) }
        case .capture:
            guard let image = crop(snap, local) else { return }
            let c = Capture(image: outputScaled(image, scale: snap.scale), scale: outputScale(snap.scale), kind: .area)
            c.screenRect = global
            deliver(c)
        }
    }

    /// Area selection used by the editor's "Add new screenshot" (no after-capture action).
    func captureAreaForEditor() async -> Capture? {
        guard !busy, !SelectionOverlay.isActive, ensurePermission() else { return nil }
        busy = true
        defer { busy = false }
        guard let snaps = try? await ScreenCapturer.snapshotAllDisplays(),
              let result = await SelectionOverlay.present(snapshots: snaps, mode: .area, frozen: true, initial: nil) else { return nil }
        switch result {
        case .area(let snap, let rect, _), .window(let snap, _, let rect):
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
            let chosen: [DisplaySnapshot]
            if Settings.shared.fullscreenAllDisplays {
                // Left to right, like the displays are arranged.
                chosen = snaps.sorted { $0.globalFrame.minX < $1.globalFrame.minX }
            } else {
                chosen = [snaps.first(where: { $0.screenFrame.contains(mouse) }) ?? snaps.first].compactMap { $0 }
            }
            for snap in chosen {
                deliver(Capture(image: outputScaled(snap.image, scale: snap.scale), scale: outputScale(snap.scale), kind: .fullscreen))
            }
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
            let c = Capture(image: outputScaled(img, scale: snap.scale), scale: outputScale(snap.scale), kind: .previous)
            c.screenRect = prev.rect
            deliver(c)
        } catch { report(error) }
    }

    func selfTimer(seconds: Int) async {
        guard !busy, ensurePermission() else { return }
        await Countdown.run(seconds: seconds)
        // The screen freezes now, with whatever menus or hover states you opened.
        await captureArea(mode: .area)
    }

    func openImageForAnnotation() {
        NSApp.activate(ignoringOtherApps: true)
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image, EditorProject.utType]
        panel.allowsMultipleSelection = true
        guard panel.runModal() == .OK else { return }
        for url in panel.urls {
            if EditorProject.isProject(url) { AnnotateWindowController.openProject(at: url) }
            else if let c = Capture.load(from: url) { AnnotateWindowController.open(c) }
            else { Toast.show("Couldn't open image", detail: url.lastPathComponent) }
        }
    }

    func annotateClipboard() {
        let pb = NSPasteboard.general
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingContentsConformToTypes: ["public.image"]]) as? [URL],
           let url = urls.first, let c = Capture.load(from: url) {
            c.savedURL = nil
            AnnotateWindowController.open(c)
        } else if let img = NSImage(pasteboard: pb), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            let scale = max(1, (CGFloat(cg.width) / max(1, img.size.width)).rounded())
            AnnotateWindowController.open(Capture(image: cg, scale: scale, kind: .opened))
        } else {
            Toast.show("No image on the clipboard")
        }
    }

    // MARK: Helpers

    private func snapshotWithIconsHidden() async throws -> [DisplaySnapshot] {
        // Icons already hidden from the menu bar: keep the cover in the capture.
        if DesktopIconHider.shared.isShowing {
            return try await ScreenCapturer.snapshotAllDisplays(includingOwnWindows: DesktopIconHider.shared.windowIDs)
        }
        guard Settings.shared.hideDesktopIcons else { return try await ScreenCapturer.snapshotAllDisplays() }
        let ids = DesktopIconHider.shared.show()
        defer { DesktopIconHider.shared.hide() }
        try await Task.sleep(nanoseconds: 120_000_000) // let the cover draw
        return try await ScreenCapturer.snapshotAllDisplays(includingOwnWindows: ids)
    }

    /// A fresh capture of one display (for captures without a frozen screen).
    private func liveSnapshot(of snap: DisplaySnapshot) async throws -> DisplaySnapshot? {
        // Let the overlay windows leave the screen first.
        try await Task.sleep(nanoseconds: 80_000_000)
        let pinned = DesktopIconHider.shared.isShowing
        let ids = pinned ? DesktopIconHider.shared.windowIDs
            : (Settings.shared.hideDesktopIcons ? DesktopIconHider.shared.show() : [])
        defer { if !pinned && !ids.isEmpty { DesktopIconHider.shared.hide() } }
        if !pinned && !ids.isEmpty { try await Task.sleep(nanoseconds: 120_000_000) }
        return try await ScreenCapturer.snapshotAllDisplays(includingOwnWindows: ids).first { $0.displayID == snap.displayID }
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

    /// Run the after-capture actions. They combine, as in CleanShot: for
    /// example save and also show the overlay, or copy and also pin.
    func deliver(_ capture: Capture) {
        lastCapture = capture
        if Settings.shared.playSound { Shutter.play() }
        let actions = actionOverride ?? Settings.shared.afterCaptureActions
        actionOverride = nil
        var notes: [String] = []
        if actions.contains(.save) {
            if capture.saveToFolder() != nil { notes.append("Saved") } else { notes.append("Couldn't save") }
        }
        if actions.contains(.copy) {
            capture.copyToClipboard()
            notes.append("Copied")
        }
        if actions.contains(.showOverlay) { QuickAccessController.shared.show(capture) }
        if actions.contains(.annotate) { AnnotateWindowController.open(capture) }
        if actions.contains(.pin) { PinWindow.pin(capture) }
        // Say what happened when nothing visible does.
        if actions.isDisjoint(with: [.showOverlay, .annotate, .pin]) {
            if actions.contains(.save), let url = capture.savedURL {
                Toast.show(notes.joined(separator: " and "), detail: url.lastPathComponent)
            } else if !notes.isEmpty {
                Toast.show(notes == ["Copied"] ? "Copied to clipboard" : notes.joined(separator: " and "))
            }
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
        return windowIDs
    }

    var windowIDs: [CGWindowID] { windows.map { CGWindowID($0.windowNumber) } }

    func hide() {
        windows.forEach { $0.orderOut(nil) }
        windows = []
    }

    /// Hidden on request (menu bar → Hide Desktop Icons), not just during a capture.
    private(set) var pinnedHidden = false
    var isShowing: Bool { !windows.isEmpty }

    func toggle() {
        pinnedHidden.toggle()
        if pinnedHidden { _ = show() } else { hide() }
        Toast.show(pinnedHidden ? "Desktop icons hidden" : "Desktop icons shown")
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
