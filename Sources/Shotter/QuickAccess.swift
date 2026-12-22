import AppKit
import ShotterCore

/// The floating thumbnails that appear in a screen corner after each capture.
/// Non-activating panels, so the app you were typing in keeps focus.
@MainActor
final class QuickAccessController {
    static let shared = QuickAccessController()

    private(set) var panels: [QuickAccessPanel] = []
    private(set) var recentlyClosed: [Capture] = []
    private let spacing: CGFloat = 12
    private let margin: CGFloat = 20
    private let maxVisible = 6

    /// The display the stack lives on, picked when the first thumbnail appears.
    private var anchorScreen: NSScreen?

    func show(_ capture: Capture) {
        if panels.isEmpty { anchorScreen = nil }
        let panel = QuickAccessPanel(capture: capture, controller: self)
        panels.append(panel)
        // Oldest beyond the limit go away quietly.
        while panels.count > maxVisible { close(panels.first!, animated: false, remember: true) }
        // ...and so do those that no longer fit on the screen (tall
        // captures, a small display). They can be brought back with
        // Restore Recently Closed.
        while panels.count > 1, stackHeight > screen.visibleFrame.height - margin * 2 {
            close(panels.first!, animated: false, remember: true)
        }
        layout(newest: panel)
    }

    var screen: NSScreen {
        if let s = anchorScreen, NSScreen.screens.contains(s) { return s }
        let s: NSScreen
        switch Settings.shared.overlayDisplay {
        case .main: s = NSScreen.screens.first ?? NSScreen.main!
        case .withCursor:
            let mouse = NSEvent.mouseLocation
            s = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        }
        anchorScreen = s
        return s
    }

    private var stackHeight: CGFloat {
        panels.reduce(0) { $0 + $1.frame.height } + spacing * CGFloat(max(0, panels.count - 1))
    }

    /// Stack panels upward from the corner (or downward for top corners).
    func layout(newest: QuickAccessPanel? = nil) {
        let vf = screen.visibleFrame
        let corner = Settings.shared.overlayCorner
        let left = corner == .bottomLeft || corner == .topLeft
        let bottom = corner == .bottomLeft || corner == .bottomRight
        var offset: CGFloat = margin
        for panel in panels.reversed() {
            let size = panel.frame.size
            let x = left ? vf.minX + margin : vf.maxX - margin - size.width
            let y = bottom ? vf.minY + offset : vf.maxY - offset - size.height
            let target = NSRect(x: x, y: y, width: size.width, height: size.height)
            if panel === newest {
                // Slide in from the screen edge.
                var start = target
                start.origin.x = left ? vf.minX - size.width : vf.maxX
                panel.setFrame(start, display: false)
                panel.alphaValue = 0
                panel.orderFrontRegardless()
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.28
                    ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
                    panel.animator().setFrame(target, display: true)
                    panel.animator().alphaValue = 1
                }
            } else {
                NSAnimationContext.runAnimationGroup { ctx in
                    ctx.duration = 0.22
                    panel.animator().setFrame(target, display: true)
                }
            }
            offset += size.height + spacing
        }
        panels.forEach { $0.thumbnail.isNewest = ($0 === panels.last) }
    }

    func close(_ panel: QuickAccessPanel, animated: Bool = true, remember: Bool = true, towardEdge: Bool = false) {
        guard let i = panels.firstIndex(where: { $0 === panel }) else { return }
        panels.remove(at: i)
        panel.stopTimer()
        if remember {
            recentlyClosed.append(panel.capture)
            if recentlyClosed.count > 10 { recentlyClosed.removeFirst() }
        }
        if animated {
            let corner = Settings.shared.overlayCorner
            let left = corner == .bottomLeft || corner == .topLeft
            var end = panel.frame
            if towardEdge { end.origin.x = left ? screen.visibleFrame.minX - end.width : screen.visibleFrame.maxX }
            NSAnimationContext.runAnimationGroup({ ctx in
                ctx.duration = 0.2
                panel.animator().alphaValue = 0
                if towardEdge { panel.animator().setFrame(end, display: true) }
            }, completionHandler: { panel.orderOut(nil) })
        } else {
            panel.orderOut(nil)
        }
        layout()
    }

    /// Re-arm every thumbnail's auto-close timer, e.g. after the setting
    /// changes. A hovered thumbnail stays paused until the pointer leaves.
    func restartTimers() {
        for p in panels where !p.thumbnail.isHovering { p.startTimer() }
    }

    func closeAll() { panels.forEach { close($0, animated: true) } }

    func saveAll() {
        for p in panels { p.capture.saveToFolder() }
        if let first = panels.first?.capture.savedURL { Toast.show("Saved \(panels.count) capture\(panels.count == 1 ? "" : "s")", detail: first.deletingLastPathComponent().path) }
        closeAll()
    }

    func restoreRecentlyClosed() {
        guard let c = recentlyClosed.popLast() else { NSSound.beep(); return }
        show(c)
    }

    /// The newest screenshot (recordings can't be pinned).
    var newest: Capture? { panels.last { $0.capture.recording == nil }?.capture }
}

final class QuickAccessPanel: NSPanel {
    let capture: Capture
    let thumbnail: QuickAccessView
    private weak var controller: QuickAccessController?
    private var autoCloseTimer: Timer?
    private var swipeX: CGFloat = 0

    static func size(for capture: Capture) -> NSSize {
        let k0 = Settings.shared.overlaySize.factor
        let maxW: CGFloat = 240 * k0, maxH: CGFloat = 170 * k0, minW: CGFloat = 140 * k0
        let s = capture.pointSize
        guard s.width > 0, s.height > 0 else { return NSSize(width: maxW, height: maxH) }
        let k = min(maxW / s.width, maxH / s.height)
        let w = max(minW, (s.width * k).rounded()), h = max(70 * k0, (s.height * k).rounded())
        return NSSize(width: min(w, maxW), height: min(h, maxH))
    }

    @MainActor
    init(capture: Capture, controller: QuickAccessController) {
        self.capture = capture
        self.controller = controller
        let size = QuickAccessPanel.size(for: capture)
        thumbnail = QuickAccessView(frame: NSRect(origin: .zero, size: size), capture: capture)
        super.init(contentRect: NSRect(origin: .zero, size: size),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isFloatingPanel = true
        level = .floating
        backgroundColor = .clear
        isOpaque = false
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        becomesKeyOnlyIfNeeded = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        contentView = thumbnail
        thumbnail.panel = self
        startTimer()
    }

    override var canBecomeKey: Bool { true }

    // MARK: Actions (shared by buttons, menu and keyboard)

    @MainActor func copyAndClose() {
        capture.copyToClipboard()
        Toast.show("Copied to clipboard")
        controller?.close(self, remember: true)
    }

    @MainActor func saveAndClose() {
        // A recording is saved already; show where.
        if capture.recording != nil { revealInFinder(); controller?.close(self, remember: true); return }
        if let url = capture.saveToFolder() {
            Toast.show("Saved", detail: url.lastPathComponent)
            controller?.close(self, remember: true)
        } else { NSSound.beep() }
    }

    @MainActor func saveAs() { capture.saveAs(from: nil) }

    @MainActor func annotate() {
        if let r = capture.recording {
            guard let url = capture.savedURL, FileManager.default.fileExists(atPath: url.path) else { NSSound.beep(); return }
            controller?.close(self, remember: true)
            if r.format == .mp4 { RecordingWindowController.show(url) } else { NSWorkspace.shared.open(url) }
            return
        }
        controller?.close(self, remember: false)
        AnnotateWindowController.open(capture)
    }

    @MainActor func pin() {
        guard capture.recording == nil else { NSSound.beep(); return }
        controller?.close(self, remember: false)
        PinWindow.pin(capture)
    }

    @MainActor func closePanel() { controller?.close(self) }

    @MainActor func revealInFinder() {
        if let url = capture.savedURL { NSWorkspace.shared.activateFileViewerSelecting([url]) }
    }

    @MainActor func moveToTrash() {
        if let url = capture.savedURL { try? FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        controller?.close(self, remember: false)
    }

    @MainActor func didFinishDrag() { controller?.close(self, remember: true) }

    // MARK: Keyboard: works while the pointer is over the thumbnail.

    override func keyDown(with event: NSEvent) {
        let cmd = event.modifierFlags.contains(.command)
        let key = event.charactersIgnoringModifiers?.lowercased() ?? ""
        MainActor.assumeIsolated {
            switch (cmd, key, event.keyCode) {
            case (true, "c", _): copyAndClose()
            case (true, "s", _): event.modifierFlags.contains(.shift) && capture.recording == nil ? saveAs() : saveAndClose()
            case (true, "e", _): annotate()
            case (true, "p", _): pin()
            case (true, "w", _), (_, _, 53): closePanel()
            default: super.keyDown(with: event)
            }
        }
    }

    // MARK: Swipe toward the screen edge to dismiss

    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { return }
        if event.phase == .began { swipeX = 0 }
        swipeX += event.scrollingDeltaX
        let corner = Settings.shared.overlayCorner
        let left = corner == .bottomLeft || corner == .topLeft
        // Natural scrolling: fingers moving toward the left edge give positive deltas.
        let towardEdge = left ? swipeX > 60 : swipeX < -60
        if towardEdge {
            swipeX = 0
            MainActor.assumeIsolated { controller?.close(self, remember: true, towardEdge: true) }
        }
        if event.phase == .ended || event.phase == .cancelled { swipeX = 0 }
    }

    // MARK: Auto close

    func startTimer() {
        autoCloseTimer?.invalidate()
        autoCloseTimer = nil
        let secs = Settings.shared.overlayAutoCloseSeconds
        guard secs > 0 else { return }
        autoCloseTimer = Timer.scheduledTimer(withTimeInterval: TimeInterval(secs), repeats: false) { [weak self] _ in
            guard let self else { return }
            MainActor.assumeIsolated {
                if Settings.shared.overlayAutoCloseAction == .save, self.capture.savedURL == nil {
                    self.capture.saveToFolder()
                }
                self.controller?.close(self, towardEdge: true)
            }
        }
    }

    func stopTimer() { autoCloseTimer?.invalidate(); autoCloseTimer = nil }
}

/// The thumbnail itself: image, hover controls, drag-out as a file.
final class QuickAccessView: NSView, NSDraggingSource {
    weak var panel: QuickAccessPanel?
    private let capture: Capture
    private let imageView = NSImageView()
    private let hoverLayer = NSView()
    private var buttons: [NSView] = []
    private var mouseDownEvent: NSEvent?
    /// The newest of several thumbnails gets an accent outline, so it's
    /// clear which one ⌘C and friends act on from the menu.
    var isNewest = false { didSet { updateBorder() } }
    private let infoLabel = NSTextField(labelWithString: "")
    private var hovering = false { didSet { updateHover() } }
    var isHovering: Bool { hovering }

    init(frame: NSRect, capture: Capture) {
        self.capture = capture
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.borderWidth = 1
        layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        layer?.backgroundColor = NSColor(white: 0.15, alpha: 1).cgColor

        imageView.image = capture.nsImage
        imageView.imageScaling = .scaleProportionallyUpOrDown
        imageView.frame = bounds
        imageView.autoresizingMask = [.width, .height]
        imageView.unregisterDraggedTypes()
        addSubview(imageView)

        hoverLayer.frame = bounds
        hoverLayer.autoresizingMask = [.width, .height]
        hoverLayer.wantsLayer = true
        hoverLayer.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.45).cgColor
        hoverLayer.alphaValue = 0
        addSubview(hoverLayer)

        buildButtons()
        if let r = capture.recording {
            infoLabel.stringValue = "\(RecordingMath.clock(r.duration)) · \(Int(r.pixelSize.width)) × \(Int(r.pixelSize.height))"
            addRecordingBadge(r)
        } else {
            infoLabel.stringValue = "\(capture.image.width) × \(capture.image.height)"
        }
        infoLabel.font = .monospacedDigitSystemFont(ofSize: 10, weight: .medium)
        infoLabel.textColor = NSColor.white.withAlphaComponent(0.8)
        infoLabel.translatesAutoresizingMaskIntoConstraints = false
        hoverLayer.addSubview(infoLabel)
        NSLayoutConstraint.activate([
            infoLabel.centerXAnchor.constraint(equalTo: hoverLayer.centerXAnchor),
            infoLabel.bottomAnchor.constraint(equalTo: hoverLayer.bottomAnchor, constant: -10),
        ])
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self, userInfo: nil))
    }

    required init?(coder: NSCoder) { fatalError() }

    /// Tells a recording from a screenshot without hovering: "▶ 0:12" or "GIF 0:12".
    private func addRecordingBadge(_ r: RecordingInfo) {
        let label = NSTextField(labelWithString: "\(r.format == .gif ? "GIF" : "▶") \(RecordingMath.clock(r.duration))")
        label.font = .monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        label.textColor = .white
        label.sizeToFit()
        let badge = NSView(frame: NSRect(x: 8, y: 8, width: label.frame.width + 12, height: label.frame.height + 6))
        badge.wantsLayer = true
        badge.layer?.cornerRadius = 5
        badge.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.65).cgColor
        label.setFrameOrigin(NSPoint(x: 6, y: 3))
        badge.addSubview(label)
        addSubview(badge, positioned: .below, relativeTo: hoverLayer)
    }

    private func buildButtons() {
        let recording = capture.recording
        let copy = PillButton(title: "Copy") { [weak self] in self?.panel?.copyAndClose() }
        let save = PillButton(title: recording == nil ? "Save" : "Show") { [weak self] in self?.panel?.saveAndClose() }
        copy.toolTip = "Copy (⌘C)"
        save.toolTip = recording == nil ? "Save (⌘S)" : "Show in Finder (⌘S)"
        let stack = NSStackView(views: [copy, save])
        stack.orientation = .vertical
        stack.spacing = 6
        stack.translatesAutoresizingMaskIntoConstraints = false
        hoverLayer.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: hoverLayer.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: hoverLayer.centerYAnchor),
            copy.widthAnchor.constraint(equalToConstant: 84),
            save.widthAnchor.constraint(equalToConstant: 84),
        ])

        let close = IconButton(symbol: "xmark", tip: "Close (⌘W)") { [weak self] in self?.panel?.closePanel() }
        let editIcon = recording == nil ? "pencil.tip" : recording?.format == .mp4 ? "scissors" : "play.fill"
        let edit = IconButton(symbol: editIcon, tip: recording == nil ? "Annotate (⌘E)" : openTitle + " (⌘E)") { [weak self] in self?.panel?.annotate() }
        let pin = IconButton(symbol: "pin", tip: "Pin to screen (⌘P)") { [weak self] in self?.panel?.pin() }
        let more = IconButton(symbol: "ellipsis", tip: "More") { [weak self] in
            guard let self else { return }
            NSMenu.popUpContextMenu(self.contextMenu(), with: NSApp.currentEvent ?? NSEvent(), for: self)
        }
        for (b, corner) in [(close, 0), (edit, 1), (pin, 2), (more, 3)] where recording == nil || b !== pin {
            b.translatesAutoresizingMaskIntoConstraints = false
            hoverLayer.addSubview(b)
            var cs = [b.widthAnchor.constraint(equalToConstant: 26), b.heightAnchor.constraint(equalToConstant: 26)]
            cs.append(corner % 2 == 0 ? b.leadingAnchor.constraint(equalTo: hoverLayer.leadingAnchor, constant: 6)
                                      : b.trailingAnchor.constraint(equalTo: hoverLayer.trailingAnchor, constant: -6))
            cs.append(corner < 2 ? b.topAnchor.constraint(equalTo: hoverLayer.topAnchor, constant: 6)
                                 : b.bottomAnchor.constraint(equalTo: hoverLayer.bottomAnchor, constant: -6))
            NSLayoutConstraint.activate(cs)
        }
    }

    private func updateHover() {
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.15
            hoverLayer.animator().alphaValue = hovering ? 1 : 0
        }
    }

    override func mouseEntered(with event: NSEvent) {
        hovering = true
        panel?.stopTimer()
        // Take keyboard focus so ⌘C/⌘S/⌘E/⌘W work, without activating
        // the app (it's a non-activating panel).
        panel?.makeKey()
    }

    override func mouseExited(with event: NSEvent) {
        hovering = false
        panel?.startTimer()
    }

    private func updateBorder() {
        let several = (panel.map { _ in QuickAccessController.shared.panels.count } ?? 0) > 1
        let accent = isNewest && several
        layer?.borderWidth = accent ? 2 : 1
        layer?.borderColor = (accent ? NSColor.controlAccentColor : NSColor.white.withAlphaComponent(0.25)).cgColor
    }

    override func rightMouseDown(with event: NSEvent) {
        NSMenu.popUpContextMenu(contextMenu(), with: event, for: self)
    }

    override func mouseDown(with event: NSEvent) {
        mouseDownEvent = event
        if event.clickCount == 2 { MainActor.assumeIsolated { panel?.annotate() } }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let down = mouseDownEvent else { return }
        let d = hypot(event.locationInWindow.x - down.locationInWindow.x, event.locationInWindow.y - down.locationInWindow.y)
        guard d > 4, let url = capture.fileForDragging() else { return }
        mouseDownEvent = nil
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let thumb = capture.nsImage
        let w: CGFloat = min(bounds.width, 160)
        let h = w * (thumb.size.height / max(1, thumb.size.width))
        let p = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), contents: thumb)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation {
        context == .outsideApplication ? [.copy] : [.copy, .generic]
    }

    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        if operation != [] { MainActor.assumeIsolated { panel?.didFinishDrag() } }
    }

    private var openTitle: String { capture.recording?.format == .gif ? "Open GIF" : "Play and Trim" }

    private func contextMenu() -> NSMenu {
        let m = NSMenu()
        func add(_ title: String, _ key: String = "", _ action: @escaping () -> Void) {
            let item = ClosureMenuItem(title: title, keyEquivalent: key, action: action)
            m.addItem(item)
        }
        MainActor.assumeIsolated {
            add("Copy", "c") { [weak self] in self?.panel?.copyAndClose() }
            if capture.recording != nil {
                add(openTitle, "e") { [weak self] in self?.panel?.annotate() }
            } else {
                add("Save", "s") { [weak self] in self?.panel?.saveAndClose() }
                add("Save As…") { [weak self] in self?.panel?.saveAs() }
                add("Annotate", "e") { [weak self] in self?.panel?.annotate() }
                add("Pin to Screen", "p") { [weak self] in self?.panel?.pin() }
            }
            if capture.savedURL != nil {
                m.addItem(.separator())
                add("Show in Finder") { [weak self] in self?.panel?.revealInFinder() }
                add("Move to Trash") { [weak self] in self?.panel?.moveToTrash() }
            }
            m.addItem(.separator())
            add("Close", "w") { [weak self] in self?.panel?.closePanel() }
            add("Close All") { QuickAccessController.shared.closeAll() }
            add("Save All") { QuickAccessController.shared.saveAll() }
        }
        return m
    }
}
