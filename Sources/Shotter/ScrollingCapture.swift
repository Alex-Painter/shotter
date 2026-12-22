import AppKit
import ApplicationServices
import ScreenCaptureKit
import ShotterCore

/// Scrolling capture: the user picks a region, presses Start, then scrolls
/// (or lets Shotter scroll). Frames of the region are captured continuously
/// and stitched into one tall image as the content moves.
@MainActor
final class ScrollingCaptureController {
    private static var current: ScrollingCaptureController?
    static var isActive: Bool { current != nil }

    /// Tallest image we build, in pixels. Past this the capture stops by itself.
    static let maxHeight = 40_000

    /// `autoStart` (from a URL) starts capturing at once, scrolling by itself or not.
    static func start(displayID: CGDirectDisplayID, globalRect: CGRect, scale: CGFloat, autoStart: Bool? = nil) {
        guard current == nil, globalRect.width >= 20, globalRect.height >= 40 else {
            Toast.show("Select a larger area to scroll")
            return
        }
        let c = ScrollingCaptureController(displayID: displayID, globalRect: globalRect.integral, scale: scale)
        current = c
        c.present()
        if let auto = autoStart { c.begin(autoScroll: auto) }
    }

    private let displayID: CGDirectDisplayID
    /// Global top-left (Core Graphics) coordinates, in points.
    private let globalRect: CGRect
    private let scale: CGFloat

    private var frameWindow: NSWindow?
    private var panel: ScrollingControlPanel?
    private var previewWindow: NSPanel?
    private var preview: StitchPreviewView?
    private var keyMonitor: Any?
    private var loop: Task<Void, Never>?

    // Stitching state.
    private var plan: ScrollStitch.Plan?
    private var lastRows: ScrollStitch.Rows?
    private var frames: [Int: CGImage] = [:]       // frames still referenced by unfinished pieces
    private var finished: [CGImage] = []            // pixel copies of pieces that can no longer change
    private var finishedThumbs: [CGImage] = []
    private var frameCount = 0
    private var stillFrames = 0
    private var lostFrames = 0
    private var autoScroll = Settings.shared.scrollAutoScroll
    private var running = false

    private init(displayID: CGDirectDisplayID, globalRect: CGRect, scale: CGFloat) {
        self.displayID = displayID
        self.globalRect = globalRect
        self.scale = scale
    }

    /// The region in Cocoa (bottom-left) screen coordinates.
    private var cocoaRect: CGRect {
        let primaryHeight = NSScreen.screens.first?.frame.height ?? globalRect.maxY
        return CGRect(x: globalRect.minX, y: primaryHeight - globalRect.maxY, width: globalRect.width, height: globalRect.height)
    }

    // MARK: UI

    private func present() {
        let r = cocoaRect
        // A dashed frame just outside the region; clicks go through it.
        let pad: CGFloat = 4
        let fw = NSWindow(contentRect: r.insetBy(dx: -pad, dy: -pad), styleMask: .borderless, backing: .buffered, defer: false)
        fw.isOpaque = false
        fw.backgroundColor = .clear
        fw.ignoresMouseEvents = true
        fw.level = .statusBar
        fw.hasShadow = false
        fw.isReleasedWhenClosed = false
        fw.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        fw.contentView = RegionFrameView(inset: pad)
        fw.orderFrontRegardless()
        frameWindow = fw

        let p = ScrollingControlPanel(autoScroll: autoScroll, canAutoScroll: AXIsProcessTrusted())
        p.onStart = { [weak self] auto in self?.begin(autoScroll: auto) }
        p.onDone = { [weak self] in self?.finish() }
        p.onCancel = { [weak self] in self?.cancel() }
        let size = p.fittingSize
        let screen = NSScreen.screens.first { $0.frame.intersects(r) } ?? NSScreen.main!
        let vis = screen.visibleFrame
        var origin = CGPoint(x: r.midX - size.width / 2, y: r.minY - size.height - 14)
        if origin.y < vis.minY { origin.y = r.maxY + 14 }
        if origin.y + size.height > vis.maxY { origin.y = r.minY + 14 }   // no room outside: sit inside, at the bottom
        origin.x = min(max(origin.x, vis.minX + 8), vis.maxX - size.width - 8)
        p.setFrameOrigin(origin)
        p.orderFrontRegardless()
        p.makeKey()
        panel = p
        NSApp.activate(ignoringOtherApps: true)

        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            switch e.keyCode {
            case 53: self.cancel(); return nil                                         // Esc
            case 36, 76: if self.running { self.finish() } else { self.begin(autoScroll: self.panel?.autoScrollChecked ?? false) }; return nil
            default: return e
            }
        }
    }

    private func showPreview() {
        let r = cocoaRect
        let screen = NSScreen.screens.first { $0.frame.intersects(r) } ?? NSScreen.main!
        let vis = screen.visibleFrame
        let w: CGFloat = 150
        let h = min(vis.height - 40, max(240, r.height))
        var x = r.maxX + 16
        if x + w > vis.maxX - 8 { x = r.minX - 16 - w }
        if x < vis.minX + 8 { return }   // no room beside the region
        let y = min(max(r.midY - h / 2, vis.minY + 20), vis.maxY - h - 20)
        let pw = NSPanel(contentRect: CGRect(x: x, y: y, width: w, height: h), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        pw.isOpaque = false
        pw.backgroundColor = .clear
        pw.level = .statusBar
        pw.ignoresMouseEvents = true
        pw.hasShadow = true
        pw.isReleasedWhenClosed = false
        pw.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        let v = StitchPreviewView(frame: CGRect(x: 0, y: 0, width: w, height: h))
        pw.contentView = v
        pw.orderFrontRegardless()
        previewWindow = pw
        preview = v
    }

    private func tearDown() {
        loop?.cancel()
        loop = nil
        if let m = keyMonitor { NSEvent.removeMonitor(m) }
        keyMonitor = nil
        frameWindow?.orderOut(nil)
        panel?.orderOut(nil)
        previewWindow?.orderOut(nil)
        frameWindow = nil; panel = nil; previewWindow = nil; preview = nil
        frames = [:]; finished = []; finishedThumbs = []
        ScrollingCaptureController.current = nil
    }

    private func cancel() { tearDown() }

    // MARK: Capture loop

    private func begin(autoScroll auto: Bool) {
        guard !running else { return }
        running = true
        autoScroll = auto && AXIsProcessTrusted()
        if auto && !autoScroll {
            Toast.show("Scroll by hand", detail: "Auto-scroll needs Accessibility access for Shotter.")
        }
        Settings.shared.scrollAutoScroll = auto
        panel?.setRunning(autoScroll: autoScroll)
        showPreview()
        if autoScroll {
            // Scroll events go to the window under the pointer.
            CGWarpMouseCursorPosition(CGPoint(x: globalRect.midX, y: globalRect.midY))
        }
        loop = Task { [weak self] in await self?.run() }
    }

    private func run() async {
        guard let filter = await makeFilter() else {
            Toast.show("Scrolling capture failed", detail: "Couldn't capture that display.")
            tearDown()
            return
        }
        let config = SCStreamConfiguration()
        let display = CGDisplayBounds(displayID)
        config.sourceRect = globalRect.offsetBy(dx: -display.minX, dy: -display.minY)
        config.width = Int((globalRect.width * scale).rounded())
        config.height = Int((globalRect.height * scale).rounded())
        config.showsCursor = false
        config.captureResolution = .best

        while !Task.isCancelled && running {
            guard let img = try? await SCScreenshotManager.captureImage(contentFilter: filter, configuration: config) else {
                try? await Task.sleep(nanoseconds: 150_000_000)
                continue
            }
            if Task.isCancelled || !running { break }
            ingest(img)
            if !running { break }
            if autoScroll {
                if stillFrames >= 4 { finish(); break }   // reached the end
                scrollStep()
                try? await Task.sleep(nanoseconds: 220_000_000)
            } else {
                try? await Task.sleep(nanoseconds: 90_000_000)
            }
        }
    }

    private func makeFilter() async -> SCContentFilter? {
        guard let content = try? await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true),
              let display = content.displays.first(where: { $0.displayID == displayID }) else { return nil }
        let pid = ProcessInfo.processInfo.processIdentifier
        let own = content.applications.filter { $0.processID == pid }
        let keep = DesktopIconHider.shared.isShowing
            ? content.windows.filter { DesktopIconHider.shared.windowIDs.contains($0.windowID) } : []
        return SCContentFilter(display: display, excludingApplications: own, exceptingWindows: keep)
    }

    private func scrollStep() {
        let lines = Int32(max(40, globalRect.height * 0.45))
        guard let e = CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 1, wheel1: -lines, wheel2: 0, wheel3: 0) else { return }
        e.location = CGPoint(x: globalRect.midX, y: globalRect.midY)
        e.post(tap: .cghidEventTap)
    }

    private func ingest(_ image: CGImage) {
        guard let rows = ScrollStitch.features(of: image) else { return }
        defer { panel?.update(frames: frameCount, height: plan?.totalHeight ?? 0, width: image.width) }
        guard var p = plan, let last = lastRows else {
            plan = ScrollStitch.Plan(firstFrameHeight: image.height)
            frames[0] = image
            lastRows = rows
            frameCount = 1
            preview?.update(thumbs: finishedThumbs, tail: tailThumb())
            return
        }
        guard image.height == p.frameHeight else { return }
        guard let m = ScrollStitch.match(previous: last, current: rows) else {
            lostFrames += 1
            panel?.warn(autoScroll ? "The content changed while scrolling" : "Scroll slower, or back up a little")
            if autoScroll && lostFrames >= 6 {
                Toast.show("Scrolling stopped", detail: "The content changed too much to stitch.")
                finish()
            }
            return
        }
        if m.offset == 0 { stillFrames += 1; lostFrames = 0; return }
        stillFrames = 0
        lostFrames = 0
        panel?.warn(nil)
        let index = frameCount
        p.append(frame: index, match: m)
        frames[index] = image
        frameCount += 1
        plan = p
        lastRows = rows
        settlePieces()
        preview?.update(thumbs: finishedThumbs, tail: tailThumb())
        if p.totalHeight >= ScrollingCaptureController.maxHeight {
            Toast.show("Reached the maximum height")
            finish()
        }
    }

    /// Copy the pixels of every piece but the last two (whose ends can still
    /// be trimmed by a changing footer), so full frames can be released.
    private func settlePieces() {
        guard let p = plan else { return }
        let keepFrom = max(0, p.pieces.count - 2)
        while finished.count < keepFrom {
            let piece = p.pieces[finished.count]
            guard let frame = frames[piece.frame], let strip = Self.copyRows(frame, piece.start, piece.end) else { return }
            finished.append(strip)
            finishedThumbs.append(strip.scaled(by: min(1, 300 / CGFloat(strip.width))))
        }
        let live = Set(p.pieces[finished.count...].map(\.frame))
        for k in frames.keys where !live.contains(k) { frames[k] = nil }
    }

    private func tailThumb() -> CGImage? {
        guard let p = plan else { return nil }
        let rest = p.pieces[min(finished.count, p.pieces.count)...]
        let strips = rest.compactMap { piece in frames[piece.frame].flatMap { Self.copyRows($0, piece.start, piece.end) } }
        guard let joined = Self.stack(strips) else { return nil }
        return joined.scaled(by: min(1, 300 / CGFloat(joined.width)))
    }

    private func finish() {
        guard ScrollingCaptureController.current === self else { return }
        running = false
        loop?.cancel()
        guard let p = plan, frameCount > 0 else { tearDown(); return }
        let rest = p.pieces[min(finished.count, p.pieces.count)...].compactMap { piece in
            frames[piece.frame].flatMap { Self.copyRows($0, piece.start, piece.end) }
        }
        let image = Self.stack(finished + rest)
        tearDown()
        guard var img = image else { Toast.show("Scrolling capture failed"); return }
        var outScale = scale
        if !Settings.shared.retinaOutput && scale > 1 { img = img.scaled(by: 1 / scale); outScale = 1 }
        CaptureCoordinator.shared.deliver(Capture(image: img, scale: outScale, kind: .scrolling))
    }

    // MARK: Pixels

    /// Rows [start, end) of an image, top-left origin, as their own bitmap.
    static func copyRows(_ img: CGImage, _ start: Int, _ end: Int) -> CGImage? {
        guard end > start, let piece = img.cropping(to: CGRect(x: 0, y: start, width: img.width, height: end - start)) else { return nil }
        return stack([piece])
    }

    /// Images stacked top to bottom into one new bitmap.
    static func stack(_ parts: [CGImage]) -> CGImage? {
        guard let w = parts.map(\.width).max(), w > 0 else { return nil }
        let h = parts.reduce(0) { $0 + $1.height }
        guard h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                         space: parts[0].colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                         bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return nil }
        var top = 0
        for part in parts {
            // CG contexts are bottom-left: a part at `top` sits at h - top - height.
            ctx.draw(part, in: CGRect(x: 0, y: h - top - part.height, width: part.width, height: part.height))
            top += part.height
        }
        return ctx.makeImage()
    }
}

extension ScrollStitch {
    /// Row features of an image: luminance, downsampled across, every row kept.
    static func features(of image: CGImage) -> Rows? {
        let w = min(image.width, 480), h = image.height
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                                space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue)
        else { return nil }
        ctx.interpolationQuality = .low
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let data = ctx.data else { return nil }
        // Bitmap memory starts with the top row.
        let buf = UnsafeBufferPointer(start: data.assumingMemoryBound(to: UInt8.self), count: w * h)
        return rowFeatures(gray: buf, width: w, height: h, bytesPerRow: w, buckets: 48)
    }
}

/// Dashed outline around the region being captured or recorded.
final class RegionFrameView: NSView {
    let inset: CGFloat
    init(inset: CGFloat) { self.inset = inset; super.init(frame: .zero) }
    required init?(coder: NSCoder) { fatalError() }
    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: inset - 1.5, dy: inset - 1.5)
        let path = NSBezierPath(roundedRect: r, xRadius: 3, yRadius: 3)
        path.lineWidth = 2
        NSColor.black.withAlphaComponent(0.35).setStroke()
        path.stroke()
        path.setLineDash([6, 4], count: 2, phase: 0)
        NSColor(calibratedRed: 0.24, green: 0.56, blue: 1.0, alpha: 1).setStroke()
        path.stroke()
    }
}

/// Start / Done / Cancel, the auto-scroll switch and a live size readout.
final class ScrollingControlPanel: NSPanel {
    var onStart: ((Bool) -> Void)?
    var onDone: (() -> Void)?
    var onCancel: (() -> Void)?

    private let startButton = NSButton(title: "Start Capture", target: nil, action: nil)
    private let doneButton = NSButton(title: "Done", target: nil, action: nil)
    private let cancelButton = NSButton(title: "Cancel", target: nil, action: nil)
    private let autoCheck = NSButton(checkboxWithTitle: "Auto-scroll", target: nil, action: nil)
    private let status = NSTextField(labelWithString: "Press Start, then scroll the content slowly")
    private let warning = NSTextField(labelWithString: "")

    var autoScrollChecked: Bool { autoCheck.state == .on }

    init(autoScroll: Bool, canAutoScroll: Bool) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        level = .statusBar
        hasShadow = true
        isReleasedWhenClosed = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        becomesKeyOnlyIfNeeded = false

        let bg = NSVisualEffectView()
        bg.material = .hudWindow
        bg.state = .active
        bg.blendingMode = .behindWindow
        bg.appearance = NSAppearance(named: .vibrantDark)
        bg.wantsLayer = true
        bg.layer?.cornerRadius = 12

        startButton.target = self; startButton.action = #selector(startTapped)
        startButton.bezelStyle = .rounded
        startButton.keyEquivalent = "\r"
        startButton.setAccessibilityIdentifier("scrolling.start")
        doneButton.target = self; doneButton.action = #selector(doneTapped)
        doneButton.bezelStyle = .rounded
        doneButton.isHidden = true
        doneButton.setAccessibilityIdentifier("scrolling.done")
        cancelButton.target = self; cancelButton.action = #selector(cancelTapped)
        cancelButton.bezelStyle = .rounded
        cancelButton.setAccessibilityIdentifier("scrolling.cancel")
        autoCheck.state = autoScroll ? .on : .off
        autoCheck.toolTip = canAutoScroll ? "Shotter scrolls the content for you"
            : "Needs Accessibility access for Shotter (System Settings → Privacy & Security → Accessibility)"
        status.font = .systemFont(ofSize: 12)
        status.textColor = .secondaryLabelColor
        warning.font = .systemFont(ofSize: 11, weight: .medium)
        warning.textColor = .systemYellow
        warning.isHidden = true

        let buttons = NSStackView(views: [autoCheck, cancelButton, startButton, doneButton])
        buttons.spacing = 8
        let stack = NSStackView(views: [status, warning, buttons])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        bg.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: bg.leadingAnchor), stack.trailingAnchor.constraint(equalTo: bg.trailingAnchor),
            stack.topAnchor.constraint(equalTo: bg.topAnchor), stack.bottomAnchor.constraint(equalTo: bg.bottomAnchor),
        ])
        contentView = bg
        setContentSize(bg.fittingSize)
    }

    override var canBecomeKey: Bool { true }
    var fittingSize: CGSize { contentView?.fittingSize ?? .zero }

    func setRunning(autoScroll: Bool) {
        startButton.isHidden = true
        autoCheck.isHidden = true
        doneButton.isHidden = false
        doneButton.keyEquivalent = "\r"
        status.stringValue = autoScroll ? "Scrolling… press Done to stop early" : "Scroll the content slowly, then press Done"
        resize()
    }

    func update(frames: Int, height: Int, width: Int) {
        guard doneButton.isHidden == false else { return }
        status.stringValue = "\(width) × \(height) px"
        resize()
    }

    func warn(_ text: String?) {
        warning.stringValue = text ?? ""
        warning.isHidden = text == nil
        resize()
    }

    private func resize() {
        let old = frame
        let size = fittingSize
        guard size != old.size else { return }
        setFrame(CGRect(x: old.midX - size.width / 2, y: old.maxY - size.height, width: size.width, height: size.height), display: true)
    }

    @objc private func startTapped() { onStart?(autoCheck.state == .on) }
    @objc private func doneTapped() { onDone?() }
    @objc private func cancelTapped() { onCancel?() }
}

/// The stitched result so far, scaled to fit across, newest rows at the bottom.
final class StitchPreviewView: NSView {
    private var thumbs: [CGImage] = []
    private var tail: CGImage?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.cornerRadius = 10
        layer?.masksToBounds = true
        layer?.backgroundColor = NSColor.black.withAlphaComponent(0.55).cgColor
    }
    required init?(coder: NSCoder) { fatalError() }

    func update(thumbs: [CGImage], tail: CGImage?) {
        self.thumbs = thumbs
        self.tail = tail
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let parts = thumbs + [tail].compactMap { $0 }
        guard let w = parts.map(\.width).max(), w > 0 else { return }
        let inner = bounds.insetBy(dx: 8, dy: 8)
        let k = inner.width / CGFloat(w)
        let total = parts.reduce(CGFloat(0)) { $0 + CGFloat($1.height) * k }
        // Bottom-aligned once it's taller than the view, like a growing scroll.
        var y = total > inner.height ? inner.minY : inner.maxY - total
        ctx.saveGState()
        ctx.clip(to: inner)
        ctx.interpolationQuality = .medium
        for part in parts.reversed() {
            let h = CGFloat(part.height) * k
            ctx.draw(part, in: CGRect(x: inner.minX, y: y, width: CGFloat(part.width) * k, height: h))
            y += h
            if y > inner.maxY { break }
        }
        ctx.restoreGState()
    }
}
