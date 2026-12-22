import AppKit
import AVFoundation
import ShotterCore

/// One screen recording from picking the target to the finished file:
/// control bar, countdown, pause, restart, discard, stop, then converting
/// and saving.
@MainActor
final class RecordingController {
    enum State: String { case preparing, starting, recording, paused, finishing }

    private(set) static var current: RecordingController?
    static var isActive: Bool { current != nil }

    private let target: RecordingTarget
    /// After-capture actions a URL asked for, if any.
    private let actions: Set<AfterCaptureAction>?
    private(set) var state: State = .preparing { didSet { stateChanged() } }
    private var recorder: ScreenRecorder?
    private var format = Settings.shared.recordingFormat
    private var usesMicrophone = false
    private var startedAt = Date()

    private let bar = RecordingBar()
    private var frameWindow: NSWindow?
    private var keyMonitor: Any?
    private var ticker: Timer?
    private var startTask: Task<Void, Never>?
    private var activity: NSObjectProtocol?
    private var coversDesktop = false
    private var quitWaiters: [() -> Void] = []

    /// Show the control bar for a target. `startNow` skips it and the countdown.
    static func prepare(_ target: RecordingTarget, actions: Set<AfterCaptureAction>? = nil, startNow: Bool = false) {
        guard current == nil else { return }
        let c = RecordingController(target: target, actions: actions)
        current = c
        c.present()
        if startNow { c.start(countdown: 0) }
    }

    private init(target: RecordingTarget, actions: Set<AfterCaptureAction>?) {
        self.target = target
        self.actions = actions
    }

    var elapsed: Double { state == .recording || state == .paused ? recorder?.elapsed ?? 0 : 0 }
    var barFrame: CGRect { bar.frame }

    // MARK: Commands

    /// The record shortcut again: start when ready, stop when recording.
    func primaryAction() {
        switch state {
        case .preparing: start(countdown: Settings.shared.recordingCountdown)
        case .starting: cancel()
        case .recording, .paused: stop()
        case .finishing: NSSound.beep()
        }
    }

    func togglePause() {
        switch state {
        case .recording: recorder?.pause(); state = .paused
        case .paused: recorder?.resume(); state = .recording
        default: NSSound.beep()
        }
    }

    func stop() {
        guard state == .recording || state == .paused, let recorder else { return }
        state = .finishing
        Task { await finish(recorder) }
    }

    func restart() {
        guard state == .recording || state == .paused, let recorder,
              confirm("Restart the recording?", detail: "What you recorded so far is deleted.", button: "Restart") else { return }
        self.recorder = nil
        state = .starting
        startTask = Task {
            await recorder.cancel()
            await begin(countdown: 0)
        }
    }

    func discard() {
        guard state == .recording || state == .paused, let recorder,
              confirm("Discard the recording?", detail: "It is deleted and can't be brought back.", button: "Discard") else { return }
        self.recorder = nil
        state = .finishing
        Task {
            await recorder.cancel()
            tearDown()
        }
    }

    /// Before recording: close the bar.
    func cancel() {
        switch state {
        case .preparing: tearDown()
        case .starting: startTask?.cancel()   // `begin` cleans up
        default: break
        }
    }

    /// Quitting: save what's there first. `done` always runs.
    func finishBeforeQuitting(_ done: @escaping () -> Void) {
        quitWaiters.append(done)
        switch state {
        case .preparing, .starting: cancel()
        case .recording, .paused: stop()
        case .finishing: break
        }
    }

    /// Ask, with the recording paused meanwhile. Short ones aren't worth a question.
    private func confirm(_ title: String, detail: String, button: String) -> Bool {
        guard elapsed >= 5 else { return true }
        let wasRecording = state == .recording
        if wasRecording { togglePause() }
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: button).hasDestructiveAction = true
        alert.addButton(withTitle: "Keep Recording")
        NSApp.activate(ignoringOtherApps: true)
        let yes = alert.runModal() == .alertFirstButtonReturn
        // The recording may have ended by itself while the question was up.
        guard state == .paused else { return false }
        if !yes, wasRecording { togglePause() }
        return yes
    }

    // MARK: Start

    private func start(countdown: Int) {
        guard state == .preparing else { return }
        state = .starting
        startTask = Task { await begin(countdown: countdown) }
    }

    private func begin(countdown: Int) async {
        let s = Settings.shared
        format = s.recordingFormat
        var options = RecordingOptions()
        options.fps = s.recordingFPS
        options.retina = s.recordingRetina
        options.showsCursor = s.recordingCursor
        options.showsClicks = s.recordingClicks
        // A GIF has no sound, so don't ask for the microphone either.
        options.systemAudio = format == .mp4 && s.recordingSystemAudio
        options.microphone = format == .mp4 && s.recordingMicrophone
        if options.microphone {
            let allowed = await MicrophoneAccess.request()
            if !allowed {
                s.recordingMicrophone = false
                bar.refreshOptions()
                state = .preparing
                return
            }
        }
        usesMicrophone = options.microphone

        if countdown > 0 { await Countdown.run(seconds: countdown) }
        if Task.isCancelled { tearDown(); return }

        do {
            if s.hideDesktopIcons, !DesktopIconHider.shared.isShowing {
                _ = DesktopIconHider.shared.show()
                coversDesktop = true
                try await Task.sleep(nanoseconds: 120_000_000)   // let the cover draw
            }
            let url = try RecordingFiles.workFile("mp4")
            let r = try await ScreenRecorder.make(target: target, options: options, url: url)
            r.onInterrupted = { [weak self] error in
                MainActor.assumeIsolated { self?.interrupted(error) }
            }
            recorder = r
            startedAt = Date()
            try await r.start()
            if Task.isCancelled {
                await r.cancel()
                tearDown()
                return
            }
            state = .recording
        } catch {
            tearDown()
            if case CaptureError.noPermission = error { OnboardingWindowController.show(); return }
            if error is CancellationError { return }
            Toast.show("Couldn't start recording", detail: error.localizedDescription, duration: 3)
            NSLog("shotter: recording failed to start: \(error)")
        }
    }

    private func interrupted(_ error: Error?) {
        guard state == .recording || state == .paused else { return }
        Toast.show("Recording stopped", detail: error?.localizedDescription, duration: 3)
        stop()
    }

    // MARK: Finish

    private func finish(_ recorder: ScreenRecorder) async {
        do {
            let duration = try await recorder.stop()
            if Settings.shared.playSound { Shutter.play() }
            let poster = try? await RecordingExport.poster(of: recorder.url)
            var file = recorder.url
            var size = CGSize(width: recorder.pixelWidth, height: recorder.pixelHeight)
            var saved = RecordingFormat.mp4
            if format == .gif {
                let gif = file.deletingPathExtension().appendingPathExtension("gif")
                do {
                    try await RecordingExport.gif(from: file, to: gif, fps: Settings.shared.gifFPS, maxWidth: Settings.shared.gifWidth)
                    try? FileManager.default.removeItem(at: file)
                    file = gif
                    saved = .gif
                    size = RecordingFiles.imageSize(of: gif) ?? size
                } catch {
                    // Keep the video rather than lose the recording.
                    try? FileManager.default.removeItem(at: gif)
                    NSLog("shotter: GIF export failed: \(error)")
                    Toast.show("Couldn't make a GIF", detail: "Saved as a video instead.", duration: 3)
                }
            } else if usesMicrophone && Settings.shared.recordingSystemAudio {
                let mixed = file.deletingPathExtension().appendingPathExtension("mixed.mp4")
                do {
                    try await RecordingExport.mixAudio(from: file, to: mixed)
                    try? FileManager.default.removeItem(at: file)
                    file = mixed
                } catch {
                    // Still a good file, with two audio tracks.
                    try? FileManager.default.removeItem(at: mixed)
                    NSLog("shotter: mixing audio failed: \(error)")
                }
            }
            let info = RecordingInfo(format: saved, duration: duration, pixelSize: size)
            let url = RecordingFiles.moveToSaveFolder(file, date: startedAt, format: saved)
            tearDown()
            if let capture = Capture(recording: info, poster: poster, url: url) {
                CaptureCoordinator.shared.deliverRecording(capture, actions: actions)
            } else {
                Toast.show("Recording saved", detail: url.lastPathComponent)
            }
        } catch {
            tearDown()
            Toast.show("Recording failed", detail: error.localizedDescription, duration: 3)
            NSLog("shotter: recording failed: \(error)")
        }
    }

    private func tearDown() {
        ticker?.invalidate()
        ticker = nil
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        keyMonitor = nil
        if let activity { ProcessInfo.processInfo.endActivity(activity) }
        activity = nil
        if coversDesktop, !DesktopIconHider.shared.pinnedHidden { DesktopIconHider.shared.hide() }
        coversDesktop = false
        bar.orderOut(nil)
        frameWindow?.orderOut(nil)
        frameWindow = nil
        recorder = nil
        if RecordingController.current === self { RecordingController.current = nil }
        NotificationCenter.default.post(name: .recordingChanged, object: nil)
        quitWaiters.forEach { $0() }
        quitWaiters = []
    }

    // MARK: UI

    /// The target in Cocoa (bottom-left) coordinates.
    private var cocoaRect: CGRect {
        let rect: CGRect
        switch target {
        case .area(_, let r): rect = r
        case .window(let info): rect = info.frame
        case .display(let id): rect = CGDisplayBounds(id)
        }
        let primaryHeight = NSScreen.screens.first?.frame.height ?? rect.maxY
        return CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    private func present() {
        if case .area = target {
            let pad: CGFloat = 4
            let w = NSWindow(contentRect: cocoaRect.insetBy(dx: -pad, dy: -pad), styleMask: .borderless, backing: .buffered, defer: false)
            w.isOpaque = false
            w.backgroundColor = .clear
            w.ignoresMouseEvents = true
            w.level = .statusBar
            w.hasShadow = false
            w.isReleasedWhenClosed = false
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            w.contentView = RegionFrameView(inset: pad)
            w.orderFrontRegardless()
            frameWindow = w
        }
        bar.onRecord = { [weak self] in self?.primaryAction() }
        bar.onCancel = { [weak self] in self?.cancel() }
        bar.onPause = { [weak self] in self?.togglePause() }
        bar.onRestart = { [weak self] in self?.restart() }
        bar.onDiscard = { [weak self] in self?.discard() }
        bar.onStop = { [weak self] in self?.stop() }
        bar.show(state, elapsed: 0)
        placeBar()
        bar.orderFrontRegardless()
        bar.makeKey()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            return MainActor.assumeIsolated {
                // Only while the bar is asking; a recording never takes keys.
                guard self.state == .preparing, self.bar.isKeyWindow else { return e }
                switch e.keyCode {
                case 53: self.cancel(); return nil
                case 36, 76: self.primaryAction(); return nil
                default: return e
                }
            }
        }
        NotificationCenter.default.post(name: .recordingChanged, object: nil)
    }

    private func placeBar() {
        let r = cocoaRect, size = bar.frame.size
        let screen = NSScreen.screens.first { $0.frame.contains(CGPoint(x: r.midX, y: r.midY)) }
            ?? NSScreen.screens.first { $0.frame.intersects(r) } ?? NSScreen.main ?? NSScreen.screens[0]
        let vis = screen.visibleFrame
        var origin = CGPoint(x: r.midX - size.width / 2, y: r.minY - size.height - 14)
        if origin.y < vis.minY + 8 { origin.y = r.maxY + 14 }
        if origin.y + size.height > vis.maxY { origin.y = max(r.minY, vis.minY) + 24 }   // no room outside
        origin.x = min(max(origin.x, vis.minX + 8), vis.maxX - size.width - 8)
        bar.setFrameOrigin(origin)
    }

    private func stateChanged() {
        bar.show(state, elapsed: elapsed)
        if state == .preparing { bar.takeKeys() } else { bar.releaseKeys() }
        frameWindow?.alphaValue = state == .preparing || state == .starting ? 1 : 0.6
        if state == .recording, ticker == nil {
            activity = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .idleDisplaySleepDisabled], reason: "Recording the screen")
            let t = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.tick() }
            }
            RunLoop.main.add(t, forMode: .common)
            ticker = t
        }
        NotificationCenter.default.post(name: .recordingChanged, object: nil)
    }

    private func tick() {
        guard state == .recording || state == .paused else { return }
        bar.update(elapsed: elapsed)
        NotificationCenter.default.post(name: .recordingChanged, object: nil)
    }
}

extension Notification.Name {
    /// Recording state or elapsed time changed (the menu bar icon follows it).
    static let recordingChanged = Notification.Name("ShotterRecordingChanged")
}

enum MicrophoneAccess {
    /// Ask once; if it was refused before, show where to turn it on.
    @MainActor
    static func request() async -> Bool {
        if AVCaptureDevice.authorizationStatus(for: .audio) == .denied {
            Toast.show("Microphone access is off", detail: "Turn on Shotter in Privacy & Security → Microphone.", duration: 4)
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone") { NSWorkspace.shared.open(url) }
            return false
        }
        return await AVCaptureDevice.requestAccess(for: .audio)
    }
}

/// Where recordings live while they're written and once they're done.
enum RecordingFiles {
    /// Not the temporary folder, which macOS may clean up.
    static func workFile(_ ext: String) throws -> URL {
        let dir = Settings.shared.dataDirectory.appendingPathComponent("Recordings", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("\(UUID().uuidString).\(ext)")
    }

    /// If the save folder can't be written, the recording stays where it is.
    @MainActor
    static func moveToSaveFolder(_ file: URL, date: Date, format: RecordingFormat) -> URL {
        let s = Settings.shared
        let name = FileNaming.expand(pattern: s.fileNamePattern, date: date, kind: CaptureKind.recording.title)
        let url = FileNaming.uniqueURL(in: s.saveFolder, name: "\(name).\(format.fileExtension)")
        do {
            try FileManager.default.createDirectory(at: s.saveFolder, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: file, to: url)
            return url
        } catch {
            NSLog("shotter: couldn't move recording: \(error)")
            Toast.show("Couldn't save to your folder", detail: "The recording is in \(file.deletingLastPathComponent().path)", duration: 5)
            return file
        }
    }

    static func imageSize(of url: URL) -> CGSize? {
        guard let src = CGImageSourceCreateWithURL(url as CFURL, nil),
              let p = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
              let w = p[kCGImagePropertyPixelWidth] as? Int, let h = p[kCGImagePropertyPixelHeight] as? Int else { return nil }
        return CGSize(width: w, height: h)
    }
}

/// The floating bar: options and Record first, then time, Pause, Restart,
/// Discard and Stop. It belongs to Shotter, so it's never in the recording.
final class RecordingBar: NSPanel {
    var onRecord: (() -> Void)?
    var onCancel: (() -> Void)?
    var onPause: (() -> Void)?
    var onRestart: (() -> Void)?
    var onDiscard: (() -> Void)?
    var onStop: (() -> Void)?

    private var acceptsKeys = true
    private let formatControl = NSSegmentedControl(labels: RecordingFormat.allCases.map(\.title), trackingMode: .selectOne, target: nil, action: nil)
    private var soundToggle: BarButton!
    private var micToggle: BarButton!
    private var clicksToggle: BarButton!
    private var pauseButton: BarButton!
    private let dot = NSTextField(labelWithString: "●")
    private let time = NSTextField(labelWithString: "0:00")
    private let message = NSTextField(labelWithString: "")
    private var optionViews: [NSView] = []
    private var recordingViews: [NSView] = []

    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        level = .statusBar
        hasShadow = true
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        becomesKeyOnlyIfNeeded = false
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let bg = NSVisualEffectView()
        bg.material = .hudWindow
        bg.state = .active
        bg.blendingMode = .behindWindow
        bg.appearance = NSAppearance(named: .vibrantDark)
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 12
        bg.layer?.masksToBounds = true
        // The material alone turns pale gray over a white page.
        let tint = NSView(frame: bg.bounds)
        tint.autoresizingMask = [.width, .height]
        tint.wantsLayer = true
        tint.layer?.backgroundColor = NSColor(white: 0.1, alpha: 0.75).cgColor
        bg.addSubview(tint)

        formatControl.target = self
        formatControl.action = #selector(formatChanged)
        formatControl.setAccessibilityIdentifier("recording.format")
        soundToggle = toggle("Sound", "speaker.wave.2.fill", "Record computer audio", #selector(soundChanged))
        micToggle = toggle("Mic", "mic.fill", "Record the microphone", #selector(micChanged))
        clicksToggle = toggle("Clicks", "cursorarrow.click.2", "Show mouse clicks", #selector(clicksChanged))
        if #unavailable(macOS 15.0) {
            clicksToggle.isEnabled = false
            clicksToggle.toolTip = "Showing mouse clicks needs macOS 15 or later"
        }
        let record = button("Record", "record.circle", "Start recording (Return)", #selector(recordTapped))
        record.symbolColor = .systemRed
        let cancel = button(nil, "xmark", "Cancel (Esc)", #selector(cancelTapped))

        dot.textColor = .systemRed
        time.font = .monospacedDigitSystemFont(ofSize: 13, weight: .medium)
        time.setAccessibilityIdentifier("recording.time")
        pauseButton = button("Pause", "pause.fill", "Pause", #selector(pauseTapped))
        let restart = button(nil, "arrow.counterclockwise", "Restart", #selector(restartTapped))
        let discard = button(nil, "trash", "Discard", #selector(discardTapped))
        let stop = button("Stop", "stop.fill", "Stop and save", #selector(stopTapped))
        stop.symbolColor = .systemRed
        message.textColor = .secondaryLabelColor

        optionViews = [formatControl, soundToggle, micToggle, clicksToggle, record, cancel]
        recordingViews = [dot, time, pauseButton, restart, discard, stop]
        let stack = NSStackView(views: optionViews + recordingViews + [message])
        stack.spacing = 8
        stack.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 8, right: 12)
        stack.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor), stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bg.topAnchor), stack.bottomAnchor.constraint(equalTo: bg.bottomAnchor),
        ])
        contentView = bg
        refreshOptions()
    }

    override var canBecomeKey: Bool { acceptsKeys }

    func takeKeys() {
        guard !acceptsKeys else { return }
        acceptsKeys = true
        makeKey()
    }

    /// Hand the keyboard back to the app being recorded.
    func releaseKeys() {
        guard acceptsKeys else { return }
        acceptsKeys = false
        if isKeyWindow {
            orderOut(nil)
            orderFrontRegardless()
        }
    }

    private func button(_ title: String?, _ symbol: String, _ tip: String, _ action: Selector) -> BarButton {
        let b = BarButton(title: title ?? "", image: NSImage(systemSymbolName: symbol, accessibilityDescription: tip) ?? NSImage(),
                          target: self, action: action)
        b.imagePosition = title == nil ? .imageOnly : .imageLeading
        b.toolTip = tip
        b.setAccessibilityLabel(tip)
        b.refusesFirstResponder = true
        return b
    }

    private func toggle(_ title: String, _ symbol: String, _ tip: String, _ action: Selector) -> BarButton {
        let b = button(title, symbol, tip, action)
        b.isToggle = true
        b.setAccessibilityIdentifier("recording.\(title.lowercased())")
        return b
    }

    func refreshOptions() {
        let s = Settings.shared
        formatControl.selectedSegment = RecordingFormat.allCases.firstIndex(of: s.recordingFormat) ?? 0
        let sound = s.recordingFormat == .mp4   // a GIF is silent
        for (b, on, enabled) in [(soundToggle!, s.recordingSystemAudio, sound), (micToggle!, s.recordingMicrophone, sound),
                                 (clicksToggle!, s.recordingClicks && clicksToggle.isEnabled, clicksToggle.isEnabled)] {
            b.isEnabled = enabled
            b.state = on && enabled ? .on : .off
        }
    }

    func show(_ state: RecordingController.State, elapsed: Double) {
        let active = state == .recording || state == .paused
        optionViews.forEach { $0.isHidden = state != .preparing }
        recordingViews.forEach { $0.isHidden = !active }
        message.isHidden = state != .starting && state != .finishing
        message.stringValue = state == .finishing ? "Saving…" : "Get ready…"
        let paused = state == .paused
        pauseButton.title = paused ? "Resume" : "Pause"
        pauseButton.image = NSImage(systemSymbolName: paused ? "play.fill" : "pause.fill", accessibilityDescription: nil)
        pauseButton.toolTip = pauseButton.title
        pauseButton.setAccessibilityLabel(pauseButton.title)
        dot.textColor = paused ? .secondaryLabelColor : .systemRed
        update(elapsed: elapsed)
        // Keep the middle of the bar where it was as its content changes.
        let old = frame
        let size = contentView?.fittingSize ?? old.size
        setFrame(CGRect(x: old.midX - size.width / 2, y: old.minY, width: size.width, height: size.height), display: true)
    }

    func update(elapsed: Double) { time.stringValue = RecordingMath.clock(elapsed) }

    @objc private func formatChanged() {
        Settings.shared.recordingFormat = RecordingFormat.allCases[max(0, formatControl.selectedSegment)]
        refreshOptions()
    }
    @objc private func soundChanged() { Settings.shared.recordingSystemAudio = soundToggle.state == .on; refreshOptions() }
    @objc private func clicksChanged() { Settings.shared.recordingClicks = clicksToggle.state == .on; refreshOptions() }
    @objc private func micChanged() {
        guard micToggle.state == .on else {
            Settings.shared.recordingMicrophone = false
            refreshOptions()
            return
        }
        Task { @MainActor in
            Settings.shared.recordingMicrophone = await MicrophoneAccess.request()
            refreshOptions()
        }
    }
    @objc private func recordTapped() { onRecord?() }
    @objc private func cancelTapped() { onCancel?() }
    @objc private func pauseTapped() { onPause?() }
    @objc private func restartTapped() { onRestart?() }
    @objc private func discardTapped() { onDiscard?() }
    @objc private func stopTapped() { onStop?() }
}

/// A button on the recording bar. It draws its own background: the system
/// styles dim in a window that isn't key, and the bar never is while recording.
private final class BarButton: NSButton {
    var symbolColor = NSColor.white { didSet { needsDisplay = true } }
    var isToggle = false { didSet { setButtonType(isToggle ? .pushOnPushOff : .momentaryChange) } }

    override var intrinsicContentSize: NSSize {
        NSSize(width: super.intrinsicContentSize.width + 16, height: 24)
    }

    override var wantsUpdateLayer: Bool { false }

    override func draw(_ dirtyRect: NSRect) {
        let on = isToggle && state == .on
        let fill = on ? NSColor.controlAccentColor : NSColor(white: 1, alpha: isHighlighted ? 0.3 : 0.14)
        fill.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()

        let alpha: CGFloat = isEnabled ? 1 : 0.35
        let text = NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 12.5, weight: .medium), .foregroundColor: NSColor.white.withAlphaComponent(alpha),
        ])
        let config = NSImage.SymbolConfiguration(pointSize: 12, weight: .semibold)
            .applying(.init(paletteColors: [symbolColor.withAlphaComponent(alpha)]))
        let symbol = image?.withSymbolConfiguration(config)
        let icon = symbol?.size ?? .zero
        let gap: CGFloat = title.isEmpty || icon.width == 0 ? 0 : 5
        var x = (bounds.width - icon.width - gap - text.size().width) / 2
        symbol?.draw(in: NSRect(x: x, y: (bounds.height - icon.height) / 2, width: icon.width, height: icon.height),
                     from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        x += icon.width + gap
        text.draw(at: NSPoint(x: x, y: (bounds.height - text.size().height) / 2))
    }
}
