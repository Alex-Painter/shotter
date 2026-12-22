import AppKit
import ShotterCore

enum SelectionMode { case area, window, text, scrolling, allInOne }

/// What to do with a selected area. Usually fixed by the mode; All-In-One
/// lets the user pick after selecting.
enum AreaIntent { case capture, text, scrolling, record }

enum SelectionResult {
    /// A rect in the snapshot's points (top-left origin).
    case area(DisplaySnapshot, CGRect, AreaIntent)
    /// A window the user clicked; rect is the window frame in the snapshot's points.
    case window(DisplaySnapshot, WindowInfo, CGRect)
}

/// Full-screen, frozen-screen selection overlay: one borderless window per
/// display, crosshair, magnifier, size readout, window highlight, Space to
/// move, arrows to nudge, Shift for square, Option from center.
@MainActor
final class SelectionOverlay {
    private var windows: [OverlayWindow] = []
    private var continuation: CheckedContinuation<SelectionResult?, Never>?
    private var previousApp: NSRunningApplication?
    private static var current: SelectionOverlay?

    static var isActive: Bool { current != nil }

    /// - frozen: show the snapshot (a still screen) rather than the live screen.
    /// - initial: a global top-left rect to start with (All-In-One remembers the last one).
    static func present(snapshots: [DisplaySnapshot], mode: SelectionMode, frozen: Bool = true,
                        initial: (displayID: CGDirectDisplayID, rect: CGRect)? = nil) async -> SelectionResult? {
        guard current == nil else { return nil }
        let overlay = SelectionOverlay()
        current = overlay
        let result = await withCheckedContinuation { cont in
            overlay.continuation = cont
            overlay.show(snapshots: snapshots, mode: mode, frozen: frozen, initial: initial)
        }
        current = nil
        return result
    }

    private func show(snapshots: [DisplaySnapshot], mode: SelectionMode, frozen: Bool,
                      initial: (displayID: CGDirectDisplayID, rect: CGRect)?) {
        previousApp = NSWorkspace.shared.frontmostApplication
        let allWindows = ScreenCapturer.visibleWindows()
        let mouse = NSEvent.mouseLocation
        var keyWindow: OverlayWindow?
        for snap in snapshots {
            var start: CGRect?
            if let initial, initial.displayID == snap.displayID {
                start = initial.rect.offsetBy(dx: -snap.globalFrame.minX, dy: -snap.globalFrame.minY)
            }
            let w = OverlayWindow(snapshot: snap, mode: mode, frozen: frozen, windows: allWindows, initial: start) { [weak self] result in
                self?.finish(result)
            }
            w.overlay = self
            windows.append(w)
            if start != nil || (keyWindow == nil && snap.screenFrame.contains(mouse)) { keyWindow = w }
        }
        for w in windows { w.orderFrontRegardless() }
        (keyWindow ?? windows.first)?.makeKey()
        (mode == .window ? SelectionView.cameraCursor : NSCursor.crosshair).set()
    }

    /// Tab: move to the next display (the pointer goes to its center).
    func cycleDisplay(from window: OverlayWindow) {
        guard windows.count > 1, let i = windows.firstIndex(where: { $0 === window }) else { return }
        let next = windows[(i + 1) % windows.count]
        let g = next.snapshot.globalFrame
        CGWarpMouseCursorPosition(CGPoint(x: g.midX, y: g.midY))
        next.makeKey()
        next.selectionView.pointerArrived()
        window.selectionView.pointerLeft()
    }

    private func finish(_ result: SelectionResult?) {
        guard let cont = continuation else { return }
        continuation = nil
        for w in windows { w.orderOut(nil) }
        windows = []
        // Give focus back to whatever the user was in, unless we're about
        // to show an editor (the caller decides that).
        if let previousApp, previousApp != NSRunningApplication.current { previousApp.activate() }
        cont.resume(returning: result)
    }
}

/// A non-activating panel: it takes keyboard focus (Esc, Return, arrows,
/// Space) even when macOS refuses to activate Shotter, which happens when
/// another app took focus in the same instant, for example one that shares
/// the shortcut.
final class OverlayWindow: NSPanel {
    let snapshot: DisplaySnapshot
    private(set) var selectionView: SelectionView!
    weak var overlay: SelectionOverlay?

    init(snapshot: DisplaySnapshot, mode: SelectionMode, frozen: Bool, windows: [WindowInfo], initial: CGRect?,
         completion: @escaping (SelectionResult?) -> Void) {
        self.snapshot = snapshot
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        level = .screenSaver
        isFloatingPanel = true
        becomesKeyOnlyIfNeeded = false
        hidesOnDeactivate = false
        isOpaque = frozen
        backgroundColor = frozen ? .black : .clear
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
        setFrame(snapshot.screenFrame, display: false)

        let container = NSView(frame: NSRect(origin: .zero, size: snapshot.screenFrame.size))
        container.wantsLayer = true
        // The frozen screen lives in a layer, so moving the mouse only
        // redraws the cheap overlay shapes above it.
        let imageLayer = CALayer()
        imageLayer.frame = container.bounds
        imageLayer.contents = snapshot.image
        imageLayer.contentsGravity = .resize
        imageLayer.magnificationFilter = .nearest
        imageLayer.isHidden = !frozen
        container.layer?.addSublayer(imageLayer)

        let view = SelectionView(frame: container.bounds, snapshot: snapshot, mode: mode, windows: windows,
                                 initial: initial, completion: completion)
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        contentView = container
        selectionView = view
        makeFirstResponder(view)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class SelectionView: NSView {
    private let snapshot: DisplaySnapshot
    /// Space switches between area and window picking, as in macOS's own ⇧⌘4.
    private var mode: SelectionMode
    private let completion: (SelectionResult?) -> Void
    /// Windows on this display in local (view) coordinates, front to back.
    private let windows: [(info: WindowInfo, rect: CGRect)]

    private enum Drag {
        case none
        case drawing
        case moving(last: CGPoint)
        /// Handle index: 0 TL, 1 T, 2 TR, 3 R, 4 BR, 5 B, 6 BL, 7 L.
        case resizing(handle: Int, start: CGRect)
    }

    private var mouse: CGPoint?
    private var anchor: CGPoint?
    private var current: CGPoint?
    private var selection: CGRect?
    private var hovered: (info: WindowInfo, rect: CGRect)?
    private var spaceDown = false
    private var lastDragPoint: CGPoint?
    private var modifiers: NSEvent.ModifierFlags = []
    private var drag: Drag = .none
    private var done = false
    /// All-In-One: the selection stays on screen, adjustable, with a toolbar.
    private let editable: Bool
    private var toolbar: AllInOneToolbar?

    private var dimColor: NSColor { NSColor.black.withAlphaComponent(0.35) }
    private let accent = NSColor(calibratedRed: 0.24, green: 0.56, blue: 1.0, alpha: 1)

    init(frame: NSRect, snapshot: DisplaySnapshot, mode: SelectionMode, windows: [WindowInfo], initial: CGRect?,
         completion: @escaping (SelectionResult?) -> Void) {
        self.snapshot = snapshot
        self.mode = mode
        self.completion = completion
        editable = mode == .allInOne
        let g = snapshot.globalFrame
        self.windows = windows.compactMap { w in
            let local = w.frame.offsetBy(dx: -g.minX, dy: -g.minY)
            let clipped = local.intersection(CGRect(origin: .zero, size: g.size))
            return clipped.isEmpty ? nil : (w, clipped)
        }
        super.init(frame: frame)
        if editable, let initial {
            let r = initial.intersection(CGRect(origin: .zero, size: g.size))
            if r.width >= 2, r.height >= 2 { selection = r }
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private var defaultIntent: AreaIntent {
        switch mode {
        case .text: return .text
        case .scrolling: return .scrolling
        default: return .capture
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        trackingAreas.forEach(removeTrackingArea)
        addTrackingArea(NSTrackingArea(rect: bounds, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect, .cursorUpdate],
                                       owner: self, userInfo: nil))
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard let window else { return }
        // Start with the crosshair where the mouse already is.
        let p = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        if bounds.contains(p) {
            mouse = p
            updateHover()
        }
        if selection != nil { DispatchQueue.main.async { self.showToolbar() } }
    }

    override func cursorUpdate(with event: NSEvent) { updateCursor() }

    private func updateCursor() {
        guard let m = mouse else { NSCursor.crosshair.set(); return }
        if editable, let sel = selection, case .none = drag {
            if let h = handle(at: m, of: sel) {
                (h == 1 || h == 5 ? NSCursor.resizeUpDown : h == 3 || h == 7 ? NSCursor.resizeLeftRight : NSCursor.crosshair).set()
                return
            }
            if sel.contains(m) { NSCursor.openHand.set(); return }
        }
        if case .moving = drag { NSCursor.closedHand.set(); return }
        (mode == .window ? SelectionView.cameraCursor : NSCursor.crosshair).set()
    }

    /// The window-picking cursor, a camera like macOS's own.
    fileprivate static let cameraCursor: NSCursor = {
        let config = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        guard let symbol = NSImage(systemSymbolName: "camera.fill", accessibilityDescription: nil)?.withSymbolConfiguration(config)
        else { return .pointingHand }
        let size = NSSize(width: symbol.size.width + 4, height: symbol.size.height + 4)
        let img = NSImage(size: size, flipped: false) { r in
            // A white halo so it reads on dark and light windows.
            for dx in [-1.0, 1.0] { for dy in [-1.0, 1.0] {
                let tinted = symbol.copy() as! NSImage
                tinted.lockFocus(); NSColor.white.set(); NSRect(origin: .zero, size: tinted.size).fill(using: .sourceAtop); tinted.unlockFocus()
                tinted.draw(in: NSRect(x: 2 + dx, y: 2 + dy, width: symbol.size.width, height: symbol.size.height))
            } }
            symbol.draw(in: NSRect(x: 2, y: 2, width: symbol.size.width, height: symbol.size.height))
            return true
        }
        return NSCursor(image: img, hotSpot: NSPoint(x: size.width / 2, y: size.height / 2))
    }()

    /// Tab moved the pointer onto / off this display.
    func pointerArrived() {
        guard let window else { return }
        mouse = convert(window.mouseLocationOutsideOfEventStream, from: nil)
        updateHover()
        window.makeFirstResponder(self)
        needsDisplay = true
    }

    func pointerLeft() {
        if anchor == nil { mouse = nil; hovered = nil }
        needsDisplay = true
    }

    // MARK: Mouse

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        window?.makeFirstResponder(self)
        NSCursor.crosshair.set()
    }

    override func mouseExited(with event: NSEvent) {
        if anchor == nil { mouse = nil; hovered = nil; needsDisplay = true }
    }

    override func mouseMoved(with event: NSEvent) {
        mouse = convert(event.locationInWindow, from: nil)
        updateHover()
        updateCursor()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        mouse = p
        window?.makeFirstResponder(self)
        if mode == .window { return }
        if editable, let sel = selection {
            if let h = handle(at: p, of: sel) {
                drag = .resizing(handle: h, start: sel)
                hideToolbar()
                return
            }
            if sel.contains(p) {
                if event.clickCount == 2 { finish(.area(snapshot, SelectionGeometry.integral(sel), .capture)); return }
                drag = .moving(last: p)
                hideToolbar()
                NSCursor.closedHand.set()
                return
            }
        }
        hideToolbar()
        drag = .drawing
        anchor = p
        current = p
        lastDragPoint = p
        selection = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = SelectionGeometry.clampPoint(convert(event.locationInWindow, from: nil), into: bounds)
        mouse = p
        switch drag {
        case .none:
            return
        case .moving(let last):
            guard let sel = selection else { return }
            selection = SelectionGeometry.clampMove(sel.offsetBy(dx: p.x - last.x, dy: p.y - last.y), into: bounds)
            drag = .moving(last: p)
        case .resizing(let h, let start):
            selection = SelectionView.resize(start, handle: h, to: p, square: event.modifierFlags.contains(.shift)).intersection(bounds)
        case .drawing:
            guard anchor != nil else { return }
            if spaceDown, let sel = selection, let last = lastDragPoint {
                // Space held: move the whole selection instead of resizing it.
                let moved = SelectionGeometry.clampMove(sel.offsetBy(dx: p.x - last.x, dy: p.y - last.y), into: bounds)
                let dx = moved.minX - sel.minX, dy = moved.minY - sel.minY
                anchor!.x += dx; anchor!.y += dy
                current!.x += dx; current!.y += dy
                selection = moved
            } else {
                current = p
                recomputeSelection()
            }
            lastDragPoint = p
            hovered = nil
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if mode == .window {
            if let hovered { finish(.window(snapshot, hovered.info, hovered.rect)) }
            return
        }
        let wasDrag = drag
        drag = .none
        switch wasDrag {
        case .moving, .resizing:
            showToolbar()
            updateCursor()
            needsDisplay = true
            return
        case .none:
            return
        case .drawing:
            break
        }
        guard anchor != nil else { return }
        if let sel = selection, sel.width >= 2, sel.height >= 2 {
            anchor = nil; current = nil
            if editable {
                selection = SelectionGeometry.integral(sel)
                showToolbar()
                needsDisplay = true
            } else {
                finish(.area(snapshot, SelectionGeometry.integral(sel), defaultIntent))
            }
        } else {
            // A click without a drag captures the window under the cursor.
            anchor = nil; current = nil; selection = nil
            updateHover()
            if let hovered {
                switch mode {
                case .area: finish(.window(snapshot, hovered.info, hovered.rect))
                case .allInOne:
                    selection = SelectionGeometry.integral(hovered.rect)
                    self.hovered = nil
                    showToolbar()
                default: finish(.area(snapshot, SelectionGeometry.integral(hovered.rect), defaultIntent))
                }
            }
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) { finish(nil) }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53: // Esc
            if anchor != nil || (editable && selection != nil) {
                anchor = nil; current = nil; selection = nil; drag = .none
                hideToolbar(); updateHover(); needsDisplay = true
            } else { finish(nil) }
        case 36, 76: // Return / Enter
            if let sel = selection, sel.width >= 2, sel.height >= 2 {
                finish(.area(snapshot, SelectionGeometry.integral(sel), defaultIntent))
            } else if let hovered {
                finish(mode == .area || mode == .window ? .window(snapshot, hovered.info, hovered.rect)
                                                        : .area(snapshot, SelectionGeometry.integral(hovered.rect), defaultIntent))
            } else if mode != .window {
                finish(.area(snapshot, bounds, defaultIntent)) // whole display
            }
        case 48: // Tab: next display
            (window as? OverlayWindow).map { w in w.overlay?.cycleDisplay(from: w) }
        case 49: // Space: held while dragging moves the selection; otherwise area ⇄ window
            if anchor == nil, !event.isARepeat, !editable, mode == .area || mode == .window {
                mode = mode == .area ? .window : .area
                updateCursor()
                updateHover()
                needsDisplay = true
            } else {
                spaceDown = true
            }
        case 123, 124, 125, 126: // arrows: nudge by 1 pt (Shift: 10 pt)
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            var d = CGPoint.zero
            switch Int(event.keyCode) {
            case 123: d.x = -step
            case 124: d.x = step
            case 125: d.y = step
            default: d.y = -step
            }
            if editable, anchor == nil, let sel = selection {
                // A finished All-In-One selection moves as a whole.
                selection = SelectionGeometry.clampMove(sel.offsetBy(dx: d.x, dy: d.y), into: bounds)
                showToolbar()
                needsDisplay = true
            } else {
                nudge(by: d)
            }
        default:
            if let ch = event.charactersIgnoringModifiers?.lowercased(), editable, selection != nil, anchor == nil {
                // All-In-One quick keys, as on the toolbar.
                switch ch {
                case "t": finishEditable(.text); return
                case "s": finishEditable(.scrolling); return
                case "c": finishEditable(.capture); return
                case "r": finishEditable(.record); return
                default: break
                }
            }
            super.keyDown(with: event)
        }
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 { spaceDown = false }
    }

    override func flagsChanged(with event: NSEvent) {
        modifiers = event.modifierFlags
        if anchor != nil { recomputeSelection(); needsDisplay = true }
    }

    private func nudge(by d: CGPoint) {
        guard let m = mouse else { return }
        let p = SelectionGeometry.clampPoint(CGPoint(x: m.x + d.x, y: m.y + d.y), into: bounds)
        mouse = p
        if anchor != nil {
            current = p
            recomputeSelection()
        } else {
            updateHover()
        }
        // Move the real pointer too, so the next drag continues from here.
        let g = snapshot.globalFrame
        CGWarpMouseCursorPosition(CGPoint(x: g.minX + p.x, y: g.minY + p.y))
        needsDisplay = true
    }

    private func recomputeSelection() {
        guard let a = anchor, let c = current else { return }
        let r = SelectionGeometry.rect(anchor: a, current: c,
                                       square: modifiers.contains(.shift), fromCenter: modifiers.contains(.option))
        selection = r.intersection(bounds)
    }

    private func updateHover() {
        guard let m = mouse, anchor == nil, !(editable && selection != nil) else { hovered = nil; return }
        hovered = windows.first { $0.rect.contains(m) }
    }

    private func finish(_ r: SelectionResult?) {
        guard !done else { return }
        done = true
        hideToolbar()
        completion(r)
    }

    fileprivate func finishEditable(_ intent: AreaIntent) {
        guard let sel = selection, sel.width >= 2, sel.height >= 2 else { NSSound.beep(); return }
        finish(.area(snapshot, SelectionGeometry.integral(sel), intent))
    }

    fileprivate func cancel() { finish(nil) }

    // MARK: Editable selection (All-In-One)

    private static func handlePoints(_ r: CGRect) -> [CGPoint] {
        [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.midX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.midY),
         CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.midX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY), CGPoint(x: r.minX, y: r.midY)]
    }

    private func handle(at p: CGPoint, of r: CGRect) -> Int? {
        SelectionView.handlePoints(r).firstIndex { hypot($0.x - p.x, $0.y - p.y) <= 7 }
    }

    /// Resize `r` by dragging handle `h` to `p`; the opposite side stays put.
    static func resize(_ r: CGRect, handle h: Int, to p: CGPoint, square: Bool) -> CGRect {
        var minX = r.minX, minY = r.minY, maxX = r.maxX, maxY = r.maxY
        if [0, 6, 7].contains(h) { minX = p.x }
        if [2, 3, 4].contains(h) { maxX = p.x }
        if [0, 1, 2].contains(h) { minY = p.y }
        if [4, 5, 6].contains(h) { maxY = p.y }
        var out = CGRect(x: min(minX, maxX), y: min(minY, maxY), width: abs(maxX - minX), height: abs(maxY - minY))
        if square, [0, 2, 4, 6].contains(h) {
            let side = max(out.width, out.height)
            // Keep the corner opposite the handle fixed.
            let fixedX = [0, 6].contains(h) ? r.maxX : r.minX, fixedY = [0, 2].contains(h) ? r.maxY : r.minY
            out = CGRect(x: p.x < fixedX ? fixedX - side : fixedX, y: p.y < fixedY ? fixedY - side : fixedY, width: side, height: side)
        }
        return out
    }

    fileprivate func setSize(width: CGFloat?, height: CGFloat?) {
        guard var sel = selection else { return }
        if let width { sel.size.width = max(2, min(width, bounds.width)) }
        if let height { sel.size.height = max(2, min(height, bounds.height)) }
        selection = SelectionGeometry.clampMove(sel, into: bounds)
        showToolbar()
        needsDisplay = true
        window?.makeFirstResponder(self)
    }

    private func showToolbar() {
        guard editable, let sel = selection else { return }
        if toolbar == nil {
            let t = AllInOneToolbar(owner: self)
            addSubview(t)
            toolbar = t
        }
        guard let t = toolbar else { return }
        t.update(size: sel.size)
        let size = t.fittingSize
        var origin = CGPoint(x: sel.midX - size.width / 2, y: sel.maxY + 10)
        if origin.y + size.height > bounds.maxY - 6 { origin.y = sel.minY - size.height - 10 }
        if origin.y < bounds.minY + 6 { origin.y = sel.maxY - size.height - 10 }
        origin.x = min(max(bounds.minX + 6, origin.x), bounds.maxX - size.width - 6)
        t.frame = CGRect(origin: origin, size: size)
        t.isHidden = false
    }

    private func hideToolbar() { toolbar?.isHidden = true }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let highlight: CGRect? = selection ?? hovered?.rect

        // Dim everything except the selection or the hovered window. With
        // "Dim screen" off, the screen only dims once something is picked.
        if highlight != nil || Settings.shared.dimScreen {
            let dim = NSBezierPath(rect: bounds)
            if let h = highlight { dim.append(NSBezierPath(rect: h)); dim.windingRule = .evenOdd }
            dimColor.setFill()
            dim.fill()
        }

        if let sel = selection {
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: sel.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1
            border.stroke()
            if editable && anchor == nil {
                for p in SelectionView.handlePoints(sel) {
                    let r = CGRect(x: p.x - 4.5, y: p.y - 4.5, width: 9, height: 9)
                    NSColor.white.setFill()
                    NSBezierPath(ovalIn: r).fill()
                    accent.setStroke()
                    let ring = NSBezierPath(ovalIn: r)
                    ring.lineWidth = 1.5
                    ring.stroke()
                }
            }
            // An All-In-One selection being adjusted shows its size in the
            // toolbar's fields instead (the label would sit under it).
            if !(editable && anchor == nil) { drawSizeLabel(for: sel) }
        } else if let h = hovered?.rect {
            accent.withAlphaComponent(0.18).setFill()
            NSBezierPath(rect: h).fill()
            accent.setStroke()
            let p = NSBezierPath(rect: h.insetBy(dx: 1.5, dy: 1.5))
            p.lineWidth = 3
            p.stroke()
        }

        guard let m = mouse else { return }
        // A finished All-In-One selection is being adjusted, not aimed.
        if editable, anchor == nil, let sel = selection, sel.insetBy(dx: -8, dy: -8).contains(m) { return }
        if case .moving = drag { return }
        if Settings.shared.showCrosshair && mode != .window {
            NSColor.white.withAlphaComponent(0.55).setStroke()
            let ch = NSBezierPath()
            ch.move(to: CGPoint(x: bounds.minX, y: m.y.rounded() + 0.5))
            ch.line(to: CGPoint(x: bounds.maxX, y: m.y.rounded() + 0.5))
            ch.move(to: CGPoint(x: m.x.rounded() + 0.5, y: bounds.minY))
            ch.line(to: CGPoint(x: m.x.rounded() + 0.5, y: bounds.maxY))
            ch.lineWidth = 1
            ch.setLineDash([4, 4], count: 2, phase: 0)
            ch.stroke()
        }
        if Settings.shared.showMagnifier && mode != .window {
            drawMagnifier(at: m)
        }
    }

    private func drawSizeLabel(for sel: CGRect) {
        let text = "\(Int(sel.width.rounded())) × \(Int(sel.height.rounded()))"
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let size = (text as NSString).size(withAttributes: attrs)
        var box = CGRect(x: sel.minX, y: sel.maxY + 6, width: size.width + 12, height: size.height + 6)
        if box.maxY > bounds.maxY { box.origin.y = sel.minY - box.height - 6 }
        if box.minY < bounds.minY { box.origin.y = sel.minY + 6 }
        box.origin.x = min(max(bounds.minX, box.minX), bounds.maxX - box.width)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 5, yRadius: 5).fill()
        (text as NSString).draw(at: CGPoint(x: box.minX + 6, y: box.minY + 3), withAttributes: attrs)
    }

    private func drawMagnifier(at m: CGPoint) {
        let cells = 15, cell: CGFloat = 8
        let side = CGFloat(cells) * cell
        let labelH: CGFloat = 20
        let origin = SelectionGeometry.magnifierOrigin(cursor: m, size: CGSize(width: side, height: side + labelH), bounds: bounds)
        let box = CGRect(origin: origin, size: CGSize(width: side, height: side))

        let scale = snapshot.scale
        let cx = Int((m.x * scale).rounded(.down)), cy = Int((m.y * scale).rounded(.down))
        let half = cells / 2
        let want = CGRect(x: cx - half, y: cy - half, width: cells, height: cells)
        let imgBounds = CGRect(x: 0, y: 0, width: snapshot.image.width, height: snapshot.image.height)
        let got = want.intersection(imgBounds)

        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.saveGState()
        let clip = CGPath(roundedRect: box, cornerWidth: 8, cornerHeight: 8, transform: nil)
        ctx.addPath(clip)
        ctx.clip()
        ctx.setFillColor(NSColor.black.cgColor)
        ctx.fill(box)
        if !got.isEmpty, let crop = snapshot.image.cropping(to: got) {
            let dest = CGRect(x: box.minX + (got.minX - want.minX) * cell,
                              y: box.minY + (got.minY - want.minY) * cell,
                              width: got.width * cell, height: got.height * cell)
            ctx.interpolationQuality = .none
            // Flip locally: the view is top-left origin, CGImage draws bottom-up.
            ctx.saveGState()
            ctx.translateBy(x: dest.minX, y: dest.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(crop, in: CGRect(origin: .zero, size: dest.size))
            ctx.restoreGState()
        }
        // Pixel grid
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.08).cgColor)
        ctx.setLineWidth(1)
        for i in 1..<cells {
            let o = CGFloat(i) * cell
            ctx.move(to: CGPoint(x: box.minX + o, y: box.minY)); ctx.addLine(to: CGPoint(x: box.minX + o, y: box.maxY))
            ctx.move(to: CGPoint(x: box.minX, y: box.minY + o)); ctx.addLine(to: CGPoint(x: box.maxX, y: box.minY + o))
        }
        ctx.strokePath()
        // Center pixel
        let c = CGRect(x: box.minX + CGFloat(half) * cell, y: box.minY + CGFloat(half) * cell, width: cell, height: cell)
        ctx.setStrokeColor(accent.cgColor)
        ctx.setLineWidth(2)
        ctx.stroke(c)
        ctx.restoreGState()

        NSColor.white.withAlphaComponent(0.9).setStroke()
        let ring = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
        ring.lineWidth = 2
        ring.stroke()

        // Coordinates and the hex color under the cursor.
        var label = "\(Int(m.x)), \(Int(m.y))"
        if let hex = pixelHex(x: cx, y: cy) { label += "  \(hex)" }
        let attrs: [NSAttributedString.Key: Any] = [
            .font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .medium),
            .foregroundColor: NSColor.white,
        ]
        let lbl = CGRect(x: box.minX, y: box.maxY + 3, width: side, height: labelH - 4)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: lbl, xRadius: 4, yRadius: 4).fill()
        let sz = (label as NSString).size(withAttributes: attrs)
        (label as NSString).draw(at: CGPoint(x: lbl.midX - sz.width / 2, y: lbl.minY + (lbl.height - sz.height) / 2), withAttributes: attrs)
    }

    private func pixelHex(x: Int, y: Int) -> String? {
        guard x >= 0, y >= 0, x < snapshot.image.width, y < snapshot.image.height,
              let px = snapshot.image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)) else { return nil }
        var data = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &data, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.draw(px, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return String(format: "#%02X%02X%02X", data[0], data[1], data[2])
    }
}

/// The toolbar beside an All-In-One selection: pick what to do with it, or
/// type an exact size.
final class AllInOneToolbar: NSVisualEffectView, NSTextFieldDelegate {
    private weak var owner: SelectionView?
    private let widthField = NSTextField()
    private let heightField = NSTextField()

    init(owner: SelectionView) {
        self.owner = owner
        super.init(frame: .zero)
        material = .hudWindow
        blendingMode = .withinWindow
        state = .active
        appearance = NSAppearance(named: .vibrantDark)
        wantsLayer = true
        layer?.cornerRadius = 10

        func button(_ title: String, _ symbol: String, _ key: String, _ action: Selector) -> NSButton {
            let b = NSButton(title: title, image: NSImage(systemSymbolName: symbol, accessibilityDescription: title) ?? NSImage(),
                             target: self, action: action)
            b.bezelStyle = .texturedRounded
            b.imagePosition = .imageLeading
            b.toolTip = "\(title) (\(key))"
            b.setAccessibilityIdentifier("allinone.\(title.lowercased())")
            return b
        }
        let capture = button("Capture", "camera.viewfinder", "Return or C", #selector(captureTapped))
        capture.keyEquivalent = "\r"
        let scrolling = button("Scrolling", "arrow.up.and.down.text.horizontal", "S", #selector(scrollingTapped))
        let text = button("Text", "text.viewfinder", "T", #selector(textTapped))
        let record = button("Record", "record.circle", "R", #selector(recordTapped))
        for f in [widthField, heightField] {
            f.alignment = .center
            f.font = .monospacedDigitSystemFont(ofSize: 12, weight: .regular)
            f.widthAnchor.constraint(equalToConstant: 52).isActive = true
            f.delegate = self
            f.target = self
            f.action = #selector(sizeEdited(_:))
            f.bezelStyle = .roundedBezel
        }
        widthField.toolTip = "Width (points)"
        heightField.toolTip = "Height (points)"
        let times = NSTextField(labelWithString: "×")
        times.textColor = .secondaryLabelColor
        let close = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "Cancel")!, target: self, action: #selector(cancelTapped))
        close.bezelStyle = .texturedRounded
        close.toolTip = "Cancel (Esc)"

        let stack = NSStackView(views: [capture, scrolling, text, record, divider(), widthField, times, heightField, divider(), close])
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 6, left: 8, bottom: 6, right: 8)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    private func divider() -> NSView {
        let v = NSBox()
        v.boxType = .separator
        v.widthAnchor.constraint(equalToConstant: 1).isActive = true
        v.heightAnchor.constraint(equalToConstant: 18).isActive = true
        return v
    }

    func update(size: CGSize) {
        if widthField.currentEditor() == nil { widthField.stringValue = "\(Int(size.width.rounded()))" }
        if heightField.currentEditor() == nil { heightField.stringValue = "\(Int(size.height.rounded()))" }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func resetCursorRects() { addCursorRect(bounds, cursor: .arrow) }

    @objc private func captureTapped() { owner?.finishEditable(.capture) }
    @objc private func scrollingTapped() { owner?.finishEditable(.scrolling) }
    @objc private func textTapped() { owner?.finishEditable(.text) }
    @objc private func recordTapped() { owner?.finishEditable(.record) }
    @objc private func cancelTapped() { owner?.cancel() }

    @objc private func sizeEdited(_ sender: NSTextField) {
        let v = CGFloat(Double(sender.stringValue.trimmingCharacters(in: .whitespaces)) ?? 0)
        guard v >= 2 else { NSSound.beep(); return }
        owner?.setSize(width: sender === widthField ? v : nil, height: sender === heightField ? v : nil)
    }
}

