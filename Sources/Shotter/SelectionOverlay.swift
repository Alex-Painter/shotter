import AppKit
import ShotterCore

enum SelectionMode { case area, window, text }

enum SelectionResult {
    /// A rect in the snapshot's points (top-left origin).
    case area(DisplaySnapshot, CGRect)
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

    static func present(snapshots: [DisplaySnapshot], mode: SelectionMode) async -> SelectionResult? {
        guard current == nil else { return nil }
        let overlay = SelectionOverlay()
        current = overlay
        let result = await withCheckedContinuation { cont in
            overlay.continuation = cont
            overlay.show(snapshots: snapshots, mode: mode)
        }
        current = nil
        return result
    }

    private func show(snapshots: [DisplaySnapshot], mode: SelectionMode) {
        previousApp = NSWorkspace.shared.frontmostApplication
        let allWindows = mode == .area || mode == .window || mode == .text ? ScreenCapturer.visibleWindows() : []
        let mouse = NSEvent.mouseLocation
        var keyWindow: OverlayWindow?
        for snap in snapshots {
            let w = OverlayWindow(snapshot: snap, mode: mode, windows: allWindows) { [weak self] result in
                self?.finish(result)
            }
            windows.append(w)
            if snap.screen.frame.contains(mouse) { keyWindow = w }
        }
        NSApp.activate(ignoringOtherApps: true)
        for w in windows { w.orderFrontRegardless() }
        (keyWindow ?? windows.first)?.makeKey()
        NSCursor.crosshair.set()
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

final class OverlayWindow: NSWindow {
    init(snapshot: DisplaySnapshot, mode: SelectionMode, windows: [WindowInfo],
         completion: @escaping (SelectionResult?) -> Void) {
        super.init(contentRect: .zero, styleMask: .borderless, backing: .buffered, defer: false)
        level = .screenSaver
        isOpaque = true
        backgroundColor = .black
        hasShadow = false
        isReleasedWhenClosed = false
        acceptsMouseMovedEvents = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        animationBehavior = .none
        setFrame(snapshot.screen.frame, display: false)

        let container = NSView(frame: NSRect(origin: .zero, size: snapshot.screen.frame.size))
        container.wantsLayer = true
        // The frozen screen lives in a layer, so moving the mouse only
        // redraws the cheap overlay shapes above it.
        let imageLayer = CALayer()
        imageLayer.frame = container.bounds
        imageLayer.contents = snapshot.image
        imageLayer.contentsGravity = .resize
        imageLayer.magnificationFilter = .nearest
        container.layer?.addSublayer(imageLayer)

        let view = SelectionView(frame: container.bounds, snapshot: snapshot, mode: mode, windows: windows, completion: completion)
        view.autoresizingMask = [.width, .height]
        container.addSubview(view)
        contentView = container
        makeFirstResponder(view)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { true }
}

final class SelectionView: NSView {
    private let snapshot: DisplaySnapshot
    private let mode: SelectionMode
    private let completion: (SelectionResult?) -> Void
    /// Windows on this display in local (view) coordinates, front to back.
    private let windows: [(info: WindowInfo, rect: CGRect)]

    private var mouse: CGPoint?
    private var anchor: CGPoint?
    private var current: CGPoint?
    private var selection: CGRect?
    private var hovered: (info: WindowInfo, rect: CGRect)?
    private var spaceDown = false
    private var lastDragPoint: CGPoint?
    private var modifiers: NSEvent.ModifierFlags = []
    private var done = false

    private let dimColor = NSColor.black.withAlphaComponent(0.35)
    private let accent = NSColor(calibratedRed: 0.24, green: 0.56, blue: 1.0, alpha: 1)

    init(frame: NSRect, snapshot: DisplaySnapshot, mode: SelectionMode, windows: [WindowInfo],
         completion: @escaping (SelectionResult?) -> Void) {
        self.snapshot = snapshot
        self.mode = mode
        self.completion = completion
        let g = snapshot.globalFrame
        self.windows = windows.compactMap { w in
            let local = w.frame.offsetBy(dx: -g.minX, dy: -g.minY)
            let clipped = local.intersection(CGRect(origin: .zero, size: g.size))
            return clipped.isEmpty ? nil : (w, clipped)
        }
        super.init(frame: frame)
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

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
        let p = window.mouseLocationOutsideOfEventStream
        if bounds.contains(convert(p, from: nil)) {
            mouse = convert(p, from: nil)
            updateHover()
        }
    }

    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }

    // MARK: Mouse

    override func mouseEntered(with event: NSEvent) {
        window?.makeKey()
        NSCursor.crosshair.set()
    }

    override func mouseExited(with event: NSEvent) {
        if anchor == nil { mouse = nil; hovered = nil; needsDisplay = true }
    }

    override func mouseMoved(with event: NSEvent) {
        mouse = convert(event.locationInWindow, from: nil)
        updateHover()
        needsDisplay = true
    }

    override func mouseDown(with event: NSEvent) {
        let p = convert(event.locationInWindow, from: nil)
        mouse = p
        if mode == .window { return }
        anchor = p
        current = p
        lastDragPoint = p
        selection = nil
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        let p = SelectionGeometry.clampPoint(convert(event.locationInWindow, from: nil), into: bounds)
        mouse = p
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
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        if mode == .window {
            if let hovered { finish(.window(snapshot, hovered.info, hovered.rect)) }
            return
        }
        guard anchor != nil else { return }
        if let sel = selection, sel.width >= 2, sel.height >= 2 {
            finish(.area(snapshot, SelectionGeometry.integral(sel)))
        } else {
            // A click without a drag captures the window under the cursor.
            anchor = nil; current = nil; selection = nil
            updateHover()
            if let hovered {
                finish(mode == .text ? .area(snapshot, hovered.rect) : .window(snapshot, hovered.info, hovered.rect))
            }
            needsDisplay = true
        }
    }

    override func rightMouseDown(with event: NSEvent) { finish(nil) }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        switch Int(event.keyCode) {
        case 53: // Esc
            if anchor != nil { anchor = nil; current = nil; selection = nil; updateHover(); needsDisplay = true }
            else { finish(nil) }
        case 36, 76: // Return / Enter
            if let sel = selection, sel.width >= 2, sel.height >= 2 {
                finish(.area(snapshot, SelectionGeometry.integral(sel)))
            } else if let hovered {
                finish(mode == .text ? .area(snapshot, hovered.rect) : .window(snapshot, hovered.info, hovered.rect))
            } else if mode != .window {
                finish(.area(snapshot, bounds)) // whole display
            }
        case 49: // Space
            spaceDown = true
        case 123, 124, 125, 126: // arrows: nudge by 1 pt (Shift: 10 pt)
            let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
            var d = CGPoint.zero
            switch Int(event.keyCode) {
            case 123: d.x = -step
            case 124: d.x = step
            case 125: d.y = step
            default: d.y = -step
            }
            nudge(by: d)
        default:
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
        guard let m = mouse, anchor == nil else { hovered = nil; return }
        hovered = windows.first { $0.rect.contains(m) }
    }

    private func finish(_ r: SelectionResult?) {
        guard !done else { return }
        done = true
        completion(r)
    }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        let highlight: CGRect? = selection ?? hovered?.rect

        // Dim everything except the selection or the hovered window.
        let dim = NSBezierPath(rect: bounds)
        if let h = highlight { dim.append(NSBezierPath(rect: h)); dim.windingRule = .evenOdd }
        dimColor.setFill()
        dim.fill()

        if let sel = selection {
            NSColor.white.setStroke()
            let border = NSBezierPath(rect: sel.insetBy(dx: -0.5, dy: -0.5))
            border.lineWidth = 1
            border.stroke()
            drawSizeLabel(for: sel)
        } else if let h = hovered?.rect {
            accent.withAlphaComponent(0.18).setFill()
            NSBezierPath(rect: h).fill()
            accent.setStroke()
            let p = NSBezierPath(rect: h.insetBy(dx: 1.5, dy: 1.5))
            p.lineWidth = 3
            p.stroke()
        }

        guard let m = mouse else { return }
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
