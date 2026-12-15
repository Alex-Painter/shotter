import AppKit

/// A screenshot pinned above all windows: move it, resize it, change its
/// opacity, nudge it with the arrow keys, or lock it so clicks pass through.
final class PinWindow: NSPanel {
    private static var pins: [PinWindow] = []
    let capture: Capture
    private let imageView = NSImageView()
    private var closeButton: IconButton!
    private var aspect: CGFloat
    private(set) var locked = false

    static var all: [PinWindow] { pins }

    @discardableResult
    static func pin(_ capture: Capture) -> PinWindow {
        let w = PinWindow(capture: capture)
        pins.append(w)
        w.orderFrontRegardless()
        w.makeKey()
        return w
    }

    static func unlockAll() { pins.forEach { $0.setLocked(false) } }
    static func closeAll() { pins.forEach { $0.close() } }

    init(capture: Capture) {
        self.capture = capture
        let size = capture.pointSize
        aspect = size.width / max(1, size.height)
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main!
        let vf = screen.visibleFrame
        // Fit big captures to 60% of the screen.
        let k = min(1, min(vf.width * 0.6 / size.width, vf.height * 0.6 / size.height))
        let s = NSSize(width: size.width * k, height: size.height * k)
        var origin = NSPoint(x: vf.midX - s.width / 2, y: vf.midY - s.height / 2)
        // An area capture pins in place, exactly over what was captured.
        if k == 1, let r = capture.screenRect {
            let primaryHeight = NSScreen.screens.first?.frame.height ?? 0
            let cocoa = NSRect(x: r.minX, y: primaryHeight - r.maxY, width: s.width, height: s.height)
            if NSScreen.screens.contains(where: { $0.visibleFrame.intersects(cocoa) }) { origin = cocoa.origin }
        }
        super.init(contentRect: NSRect(origin: origin, size: s), styleMask: [.borderless, .nonactivatingPanel, .resizable],
                   backing: .buffered, defer: false)
        level = .floating
        isFloatingPanel = true
        hidesOnDeactivate = false
        isMovableByWindowBackground = true
        hasShadow = true
        backgroundColor = .clear
        isOpaque = false
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentAspectRatio = s
        minSize = NSSize(width: 60, height: 60 / aspect)

        let container = PinContentView(frame: NSRect(origin: .zero, size: s))
        container.pin = self
        container.wantsLayer = true
        container.layer?.cornerRadius = 4
        container.layer?.masksToBounds = true
        container.layer?.borderWidth = 1
        container.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        imageView.image = capture.nsImage
        imageView.imageScaling = .scaleAxesIndependently
        imageView.frame = container.bounds
        imageView.autoresizingMask = [.width, .height]
        imageView.unregisterDraggedTypes()
        container.addSubview(imageView)
        closeButton = IconButton(symbol: "xmark", tip: "Close (Esc)") { [weak self] in self?.close() }
        closeButton.frame = NSRect(x: 6, y: s.height - 32, width: 26, height: 26)
        closeButton.autoresizingMask = [.maxXMargin, .minYMargin]
        closeButton.isHidden = true
        container.addSubview(closeButton)
        contentView = container
    }

    override var canBecomeKey: Bool { true }

    func setHover(_ on: Bool) { closeButton.isHidden = !on || locked }

    func setLocked(_ on: Bool) {
        locked = on
        ignoresMouseEvents = on
        closeButton.isHidden = true
        if on { Toast.show("Pin locked", detail: "Clicks pass through. Unlock from the menu bar icon.") }
    }

    override func close() {
        PinWindow.pins.removeAll { $0 === self }
        super.close()
    }

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        var f = frame
        switch Int(event.keyCode) {
        case 53: close(); return
        case 123: f.origin.x -= step
        case 124: f.origin.x += step
        case 125: f.origin.y -= step
        case 126: f.origin.y += step
        default:
            let k = event.charactersIgnoringModifiers ?? ""
            if event.modifierFlags.contains(.command) {
                switch k {
                case "w": close()
                case "c": capture.copyToClipboard(); Toast.show("Copied to clipboard")
                case "s": if let u = capture.saveToFolder() { Toast.show("Saved", detail: u.lastPathComponent) }
                case "e": AnnotateWindowController.open(capture); close()
                case "0": resize(toScale: 1)
                case "=", "+": resize(by: 1.1)
                case "-": resize(by: 1 / 1.1)
                default: super.keyDown(with: event)
                }
            } else if let n = Int(k), (1...9).contains(n) {
                alphaValue = CGFloat(n) / 10 + (n == 9 ? 0.1 : 0)
            } else { super.keyDown(with: event) }
            return
        }
        setFrame(f, display: true)
    }

    override func scrollWheel(with event: NSEvent) {
        // Scroll to resize around the pointer.
        let d = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 200 : event.scrollingDeltaY / 20
        resize(by: 1 + d)
    }

    override func magnify(with event: NSEvent) { resize(by: 1 + event.magnification) }

    func resize(by factor: CGFloat) {
        var f = frame
        let w = max(minSize.width, min(f.width * factor, 6000)), h = w / aspect
        f.origin.x += (f.width - w) / 2
        f.origin.y += (f.height - h) / 2
        f.size = NSSize(width: w, height: h)
        setFrame(f, display: true)
    }

    func resize(toScale s: CGFloat) {
        let size = capture.pointSize
        var f = frame
        let c = NSPoint(x: f.midX, y: f.midY)
        f.size = NSSize(width: size.width * s, height: size.height * s)
        f.origin = NSPoint(x: c.x - f.width / 2, y: c.y - f.height / 2)
        setFrame(f, display: true)
    }

    func contextMenu() -> NSMenu {
        let m = NSMenu()
        m.addItem(ClosureMenuItem(title: "Copy") { [weak self] in self?.capture.copyToClipboard(); Toast.show("Copied to clipboard") })
        m.addItem(ClosureMenuItem(title: "Save") { [weak self] in
            if let u = self?.capture.saveToFolder() { Toast.show("Saved", detail: u.lastPathComponent) }
        })
        m.addItem(ClosureMenuItem(title: "Annotate") { [weak self] in
            guard let self else { return }
            AnnotateWindowController.open(self.capture); self.close()
        })
        m.addItem(.separator())
        let opacity = NSMenuItem(title: "Opacity", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for p in [100, 90, 75, 50, 25] {
            let item = ClosureMenuItem(title: "\(p)%") { [weak self] in self?.alphaValue = CGFloat(p) / 100 }
            item.state = abs(alphaValue * 100 - CGFloat(p)) < 1 ? .on : .off
            sub.addItem(item)
        }
        opacity.submenu = sub
        m.addItem(opacity)
        m.addItem(ClosureMenuItem(title: "Actual Size") { [weak self] in self?.resize(toScale: 1) })
        m.addItem(ClosureMenuItem(title: "Lock (Click Through)") { [weak self] in self?.setLocked(true) })
        m.addItem(.separator())
        m.addItem(ClosureMenuItem(title: "Close") { [weak self] in self?.close() })
        return m
    }
}

final class PinContentView: NSView {
    weak var pin: PinWindow?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil))
    }

    override func mouseEntered(with event: NSEvent) { pin?.setHover(true) }
    override func mouseExited(with event: NSEvent) { pin?.setHover(false) }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        pin?.makeKey()
        if event.clickCount == 2, let pin {
            AnnotateWindowController.open(pin.capture)
            pin.close()
            return
        }
        // Drag anywhere to move. Asking the window server directly works
        // whatever the view's opacity (background dragging does not).
        guard let pin, !pin.locked else { return }
        pin.performDrag(with: event)
    }

    override func rightMouseDown(with event: NSEvent) {
        guard let pin else { return }
        NSMenu.popUpContextMenu(pin.contextMenu(), with: event, for: self)
    }
}
