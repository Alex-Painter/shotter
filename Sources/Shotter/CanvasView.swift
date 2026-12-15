import AppKit
import ShotterCore

/// The annotation canvas: shows the composition fitted to the view and turns
/// mouse and keyboard input into edits on the controller's state.
final class CanvasView: NSView, NSTextViewDelegate {
    unowned let editor: AnnotateWindowController

    private enum Interaction {
        case idle
        case drawing(Annotation)
        case moving(UUID, last: CGPoint)
        case handle(UUID, index: Int)
        case cropping(start: CGPoint)
        case cropMoving(last: CGPoint)
        case cropHandle(fixed: CGPoint)
    }

    private var interaction: Interaction = .idle
    var selection: UUID? { didSet { if oldValue != selection { editor.selectionChanged() }; needsDisplay = true } }
    private(set) var pendingCrop: CGRect?
    private var textView: NSTextView?
    private var editingTextID: UUID?
    private var shiftDown = false

    init(editor: AnnotateWindowController) {
        self.editor = editor
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.13, alpha: 1).cgColor
        registerForDraggedTypes([.fileURL, .png, .tiff])
    }

    required init?(coder: NSCoder) { fatalError() }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    var state: EditorState { editor.state }
    var renderer: Renderer { editor.renderer }

    // MARK: Geometry

    /// Zoom as view points per document pixel; nil fits the whole image.
    private(set) var zoom: CGFloat? { didSet { clampPan(); needsDisplay = true; editor.zoomChanged() } }
    /// How far the zoomed image is scrolled, in view points.
    private var pan = CGPoint.zero

    /// The scale that fits the whole output in the view, never larger than
    /// the capture's real (point) size.
    private var fitK: CGFloat {
        let (size, _) = renderer.layout(state)
        let avail = bounds.insetBy(dx: 28, dy: 28)
        return min(1 / renderer.scale, SelectionGeometry.fitScale(content: size, container: avail.size))
    }

    /// Zoom relative to the image's real size (1 = 100%).
    var zoomPercent: Int { Int(((zoom ?? fitK) * renderer.scale * 100).rounded()) }

    /// View scale and offset of the output: fitted and centered, or zoomed
    /// and panned (centered on any axis that still fits).
    private var fit: (k: CGFloat, offset: CGPoint) {
        let (size, _) = renderer.layout(state)
        let k = zoom ?? fitK
        let w = size.width * k, h = size.height * k
        var off = CGPoint(x: (bounds.width - w) / 2, y: (bounds.height - h) / 2)
        if zoom != nil {
            if w > bounds.width - 40 { off.x = 20 - pan.x }
            if h > bounds.height - 40 { off.y = 20 - pan.y }
        }
        return (k, off)
    }

    private func clampPan() {
        let (size, _) = renderer.layout(state)
        let k = zoom ?? fitK
        pan.x = max(0, min(pan.x, size.width * k - bounds.width + 40))
        pan.y = max(0, min(pan.y, size.height * k - bounds.height + 40))
    }

    /// Zoom by `factor`, keeping the document point under `anchor` (view
    /// coordinates) where it is.
    func zoom(by factor: CGFloat, around anchor: CGPoint? = nil) {
        let a = anchor ?? CGPoint(x: bounds.midX, y: bounds.midY)
        let doc = docPoint(a)
        let k = max(0.05 / renderer.scale, min(8 / renderer.scale, (zoom ?? fitK) * factor))
        if abs(k - fitK) < 0.001 || (zoom == nil && factor == 1) { zoom = nil; pan = .zero; return }
        zoom = k
        // Pan so `doc` sits under `a` again.
        let v = viewPoint(doc)
        pan.x += v.x - a.x
        pan.y += v.y - a.y
        clampPan()
        needsDisplay = true
    }

    func zoomToFit() { pan = .zero; zoom = nil }
    func zoomToActualSize() { setZoom(1 / renderer.scale) }
    private func setZoom(_ k: CGFloat) { zoom(by: k / (zoom ?? fitK)) }

    override func magnify(with event: NSEvent) {
        zoom(by: 1 + event.magnification, around: convert(event.locationInWindow, from: nil))
    }

    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) || event.modifierFlags.contains(.option) {
            let f = 1 + (event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.01 : event.scrollingDeltaY * 0.08)
            zoom(by: max(0.5, min(2, f)), around: convert(event.locationInWindow, from: nil))
            return
        }
        guard zoom != nil else { return super.scrollWheel(with: event) }
        pan.x -= event.scrollingDeltaX * (event.hasPreciseScrollingDeltas ? 1 : 8)
        pan.y -= event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 8)
        clampPan()
        needsDisplay = true
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        clampPan()
        editor.zoomChanged()
    }

    /// Document (image pixel) point for a view point.
    func docPoint(_ v: CGPoint) -> CGPoint {
        let (k, off) = fit
        let (_, origin) = renderer.layout(state)
        return CGPoint(x: (v.x - off.x) / k - origin.x + state.canvas.minX,
                       y: (v.y - off.y) / k - origin.y + state.canvas.minY)
    }

    func viewPoint(_ d: CGPoint) -> CGPoint {
        let (k, off) = fit
        let (_, origin) = renderer.layout(state)
        return CGPoint(x: (d.x - state.canvas.minX + origin.x) * k + off.x,
                       y: (d.y - state.canvas.minY + origin.y) * k + off.y)
    }

    func viewRect(_ r: CGRect) -> CGRect {
        let a = viewPoint(r.origin), b = viewPoint(CGPoint(x: r.maxX, y: r.maxY))
        return CGRect(x: a.x, y: a.y, width: b.x - a.x, height: b.y - a.y)
    }

    /// Hit tolerance in document units, about 6 screen points.
    private var tolerance: CGFloat { 6 / fit.k }
    private var handleRadius: CGFloat { 6 / fit.k }

    // MARK: Drawing

    override func draw(_ dirtyRect: NSRect) {
        guard let ctx = NSGraphicsContext.current?.cgContext else { return }
        let (k, off) = fit
        let (size, _) = renderer.layout(state)
        let outRect = CGRect(x: off.x, y: off.y, width: size.width * k, height: size.height * k)
        drawCheckerboard(ctx, rect: outRect)

        var s = state
        if case .drawing(let a) = interaction { s.annotations.append(a) }
        ctx.saveGState()
        ctx.translateBy(x: off.x, y: off.y)
        ctx.scaleBy(x: k, y: k)
        ctx.interpolationQuality = .high
        renderer.draw(s, in: ctx, hidden: editingTextID)
        ctx.restoreGState()

        if let id = selection, let a = state.annotations.first(where: { $0.id == id }), editingTextID != id {
            drawSelection(a)
        }
        if let crop = pendingCrop { drawCropOverlay(crop, outRect: outRect) }
    }

    private func drawCheckerboard(_ ctx: CGContext, rect: CGRect) {
        ctx.saveGState()
        ctx.clip(to: rect)
        ctx.setFillColor(NSColor(white: 0.22, alpha: 1).cgColor)
        ctx.fill(rect)
        ctx.setFillColor(NSColor(white: 0.28, alpha: 1).cgColor)
        let s: CGFloat = 8
        var y = rect.minY, row = 0
        while y < rect.maxY {
            var x = rect.minX + (row % 2 == 0 ? 0 : s)
            while x < rect.maxX { ctx.fill(CGRect(x: x, y: y, width: s, height: s)); x += s * 2 }
            y += s; row += 1
        }
        ctx.restoreGState()
    }

    private func drawSelection(_ a: Annotation) {
        let accent = NSColor.controlAccentColor
        if !a.isLineBased {
            let r = viewRect(a.bounds).insetBy(dx: -3, dy: -3)
            let p = NSBezierPath(rect: r)
            p.lineWidth = 1
            p.setLineDash([4, 3], count: 2, phase: 0)
            accent.setStroke()
            p.stroke()
        }
        for (i, h) in a.handles.enumerated() {
            let v = viewPoint(h)
            let isCurveHandle = a.isLineBased && i == 2
            let r = CGRect(x: v.x - 5, y: v.y - 5, width: 10, height: 10)
            let path = isCurveHandle ? NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)) : NSBezierPath(ovalIn: r)
            NSColor.white.setFill()
            path.fill()
            accent.setStroke()
            path.lineWidth = 2
            path.stroke()
        }
    }

    private func drawCropOverlay(_ crop: CGRect, outRect: CGRect) {
        let r = viewRect(crop)
        let dim = NSBezierPath(rect: outRect)
        dim.append(NSBezierPath(rect: r))
        dim.windingRule = .evenOdd
        NSColor.black.withAlphaComponent(0.55).setFill()
        dim.fill()
        NSColor.white.setStroke()
        let b = NSBezierPath(rect: r)
        b.lineWidth = 1.5
        b.stroke()
        // Rule of thirds.
        let thirds = NSBezierPath()
        for i in 1...2 {
            let x = r.minX + r.width * CGFloat(i) / 3, y = r.minY + r.height * CGFloat(i) / 3
            thirds.move(to: CGPoint(x: x, y: r.minY)); thirds.line(to: CGPoint(x: x, y: r.maxY))
            thirds.move(to: CGPoint(x: r.minX, y: y)); thirds.line(to: CGPoint(x: r.maxX, y: y))
        }
        NSColor.white.withAlphaComponent(0.4).setStroke()
        thirds.lineWidth = 0.5
        thirds.stroke()
        // Corner grips.
        NSColor.white.setStroke()
        let grip = NSBezierPath()
        grip.lineWidth = 3
        let g = min(14, r.width / 3, r.height / 3)
        for (x, y, sx, sy) in [(r.minX, r.minY, 1.0, 1.0), (r.maxX, r.minY, -1.0, 1.0), (r.maxX, r.maxY, -1.0, -1.0), (r.minX, r.maxY, 1.0, -1.0)] {
            grip.move(to: CGPoint(x: x + sx * g, y: y)); grip.line(to: CGPoint(x: x, y: y)); grip.line(to: CGPoint(x: x, y: y + sy * g))
        }
        grip.stroke()
        // The size the crop will have once applied (it snaps to whole pixels).
        let applied = crop.integral
        let px = "\(Int((applied.width / renderer.scale).rounded())) × \(Int((applied.height / renderer.scale).rounded()))  ↩ to crop"
        let attrs: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 11, weight: .medium), .foregroundColor: NSColor.white]
        let sz = (px as NSString).size(withAttributes: attrs)
        let box = CGRect(x: r.minX, y: max(outRect.minY, r.minY - sz.height - 10), width: sz.width + 12, height: sz.height + 6)
        NSColor.black.withAlphaComponent(0.75).setFill()
        NSBezierPath(roundedRect: box, xRadius: 4, yRadius: 4).fill()
        (px as NSString).draw(at: CGPoint(x: box.minX + 6, y: box.minY + 3), withAttributes: attrs)
    }

    // MARK: Hit testing

    private func annotation(at p: CGPoint) -> Annotation? {
        state.annotations.reversed().first { $0.hitTest(p, tolerance: tolerance) }
    }

    private func handle(at p: CGPoint, of a: Annotation) -> Int? {
        a.handles.firstIndex { hypot($0.x - p.x, $0.y - p.y) <= handleRadius * 1.4 }
    }

    // MARK: Mouse

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        commitTextEditing()
        let p = docPoint(convert(event.locationInWindow, from: nil))
        shiftDown = event.modifierFlags.contains(.shift)
        let tool = editor.tool

        if tool == .crop {
            // An existing crop box can be resized by its corners or moved.
            if let c = pendingCrop {
                let corners = [CGPoint(x: c.minX, y: c.minY), CGPoint(x: c.maxX, y: c.minY),
                               CGPoint(x: c.maxX, y: c.maxY), CGPoint(x: c.minX, y: c.maxY)]
                if let i = corners.firstIndex(where: { hypot($0.x - p.x, $0.y - p.y) <= handleRadius * 1.6 }) {
                    interaction = .cropHandle(fixed: corners[(i + 2) % 4])
                    return
                }
                if c.contains(p) {
                    if event.clickCount == 2 { applyCrop(); return }
                    interaction = .cropMoving(last: p)
                    return
                }
            }
            interaction = .cropping(start: p)
            pendingCrop = CGRect(origin: p, size: .zero)
            needsDisplay = true
            return
        }

        // Handles and the body of the selected annotation win with any tool.
        if let id = selection, let a = state.annotations.first(where: { $0.id == id }) {
            if let h = handle(at: p, of: a) {
                editor.beginChange()
                interaction = .handle(id, index: h)
                return
            }
            if a.hitTest(p, tolerance: tolerance) {
                if event.clickCount == 2, a.kind == .text { beginTextEditing(id); return }
                editor.beginChange()
                interaction = .moving(id, last: p)
                return
            }
        }

        if tool == .select {
            if let a = annotation(at: p) {
                selection = a.id
                if event.clickCount == 2, a.kind == .text { beginTextEditing(a.id); return }
                editor.beginChange()
                interaction = .moving(a.id, last: p)
            } else {
                selection = nil
            }
            return
        }

        if tool == .text {
            if let a = annotation(at: p), a.kind == .text {
                selection = a.id
                beginTextEditing(a.id)
                return
            }
            var a = editor.newAnnotation(kind: .text, at: p)
            a.points = [CGPoint(x: p.x, y: p.y - a.fontSize * 0.7)]
            editor.beginChange()
            editor.state.annotations.append(a)
            selection = a.id
            beginTextEditing(a.id, isNew: true)
            return
        }

        if tool == .counter {
            let a = editor.newAnnotation(kind: .counter, at: p)
            editor.pushUndo()
            editor.state.annotations.append(a)
            editor.growCanvas(toFit: a)
            selection = a.id
            needsDisplay = true
            return
        }

        guard let kind = tool.kind else { return }
        selection = nil
        interaction = .drawing(editor.newAnnotation(kind: kind, at: p))
        needsDisplay = true
    }

    override func mouseDragged(with event: NSEvent) {
        var p = docPoint(convert(event.locationInWindow, from: nil))
        shiftDown = event.modifierFlags.contains(.shift)
        switch interaction {
        case .idle:
            return
        case .cropping(let start), .cropHandle(let start):
            let base = state.canvas
            p = SelectionGeometry.clampPoint(p, into: base)
            pendingCrop = cropRect(anchor: start, current: p).intersection(base)
        case .cropMoving(let last):
            guard let c = pendingCrop else { return }
            pendingCrop = SelectionGeometry.clampMove(c.offsetBy(dx: p.x - last.x, dy: p.y - last.y), into: state.canvas)
            interaction = .cropMoving(last: p)
        case .drawing(var a):
            if a.isFreehand {
                // Shift on the highlighter draws a straight horizontal stroke.
                if a.kind == .highlighter && shiftDown { p.y = a.start.y; a.points = [a.start, p] }
                else if let last = a.points.last, hypot(p.x - last.x, p.y - last.y) >= 1.5 / fit.k { a.points.append(p) }
            } else if a.isLineBased {
                a.points = [a.start, shiftDown ? Annotation.snap45(from: a.start, to: p) : p]
            } else {
                let r = SelectionGeometry.rect(anchor: a.start, current: p, square: shiftDown)
                let end = CGPoint(x: p.x < a.start.x ? r.minX : r.maxX, y: p.y < a.start.y ? r.minY : r.maxY)
                a.points = [a.start, end]
            }
            interaction = .drawing(a)
        case .moving(let id, let last):
            guard let i = state.annotations.firstIndex(where: { $0.id == id }) else { return }
            editor.state.annotations[i].move(by: CGPoint(x: p.x - last.x, y: p.y - last.y))
            renderer.invalidate(id)
            interaction = .moving(id, last: p)
        case .handle(let id, let index):
            guard let i = state.annotations.firstIndex(where: { $0.id == id }) else { return }
            editor.state.annotations[i].dragHandle(index, to: p, square: shiftDown)
            renderer.invalidate(id)
        }
        needsDisplay = true
    }

    override func mouseUp(with event: NSEvent) {
        defer { interaction = .idle; needsDisplay = true }
        switch interaction {
        case .drawing(var a):
            if a.kind == .highlighter { a = editor.snapHighlighter(a) }
            let big: Bool
            if a.isFreehand { big = a.points.count > 1 || a.kind == .pencil }
            else if a.isLineBased { big = hypot(a.end.x - a.start.x, a.end.y - a.start.y) > 4 / fit.k }
            else { big = a.rect.width > 3 / fit.k && a.rect.height > 3 / fit.k }
            guard big else { return }
            editor.pushUndo()
            editor.state.annotations.append(a)
            editor.growCanvas(toFit: a)
            // Freehand marks aren't left selected; shapes are, so they can
            // be adjusted right away.
            selection = a.isFreehand ? nil : a.id
        case .moving(let id, _), .handle(let id, _):
            if let a = state.annotations.first(where: { $0.id == id }) { editor.growCanvas(toFit: a) }
            editor.endChange()
        case .cropping:
            if let c = pendingCrop, c.width < 4 || c.height < 4 { pendingCrop = nil }
            if event.clickCount == 2 { applyCrop() }
        case .cropMoving, .cropHandle:
            break
        case .idle:
            break
        }
    }

    override func flagsChanged(with event: NSEvent) {
        shiftDown = event.modifierFlags.contains(.shift)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option])
        if flags.isEmpty, let ch = event.charactersIgnoringModifiers?.lowercased().first,
           let tool = Tool.allCases.first(where: { $0.key == ch }) {
            editor.setTool(tool)
            return
        }
        if flags.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "i" {
            editor.pickScreenColor(nil)
            return
        }
        if flags.isEmpty, event.charactersIgnoringModifiers?.lowercased() == "b" {
            editor.toggleBackgroundPanel()
            return
        }
        switch Int(event.keyCode) {
        case 51, 117: deleteSelection()
        case 53:
            if pendingCrop != nil { pendingCrop = nil; needsDisplay = true }
            else if selection != nil { selection = nil }
            else { editor.closeDiscarding() }
        case 36, 76:
            if pendingCrop != nil { applyCrop() }
            else if let id = selection, state.annotations.first(where: { $0.id == id })?.kind == .text { beginTextEditing(id) }
        case 123, 124, 125, 126:
            guard let id = selection, let i = state.annotations.firstIndex(where: { $0.id == id }) else { return }
            let step = (event.modifierFlags.contains(.shift) ? 10 : 1) * renderer.scale
            let d: CGPoint = [123: CGPoint(x: -step, y: 0), 124: CGPoint(x: step, y: 0),
                              125: CGPoint(x: 0, y: step), 126: CGPoint(x: 0, y: -step)][Int(event.keyCode)]!
            editor.pushUndo()
            editor.state.annotations[i].move(by: d)
            renderer.invalidate(id)
            needsDisplay = true
        default:
            super.keyDown(with: event)
        }
    }

    func deleteSelection() {
        guard let id = selection else { return }
        editor.pushUndo()
        editor.state.annotations.removeAll { $0.id == id }
        selection = nil
    }

    func applyCrop() {
        guard let c = pendingCrop?.integral, c.width >= 2, c.height >= 2 else { pendingCrop = nil; return }
        editor.pushUndo()
        editor.state.canvas = c
        pendingCrop = nil
        needsDisplay = true
    }

    func cancelCrop() { pendingCrop = nil; needsDisplay = true }

    /// A crop box from a fixed corner to the pointer, held to the chosen
    /// aspect ratio (Shift: square).
    private func cropRect(anchor a: CGPoint, current c: CGPoint) -> CGRect {
        guard let ratio = shiftDown ? 1 : editor.cropAspect, ratio > 0 else {
            return SelectionGeometry.rect(anchor: a, current: c, square: false)
        }
        var w = abs(c.x - a.x), h = abs(c.y - a.y)
        if h == 0 || w / h > ratio { w = h * ratio } else { h = w / ratio }
        let x = c.x < a.x ? a.x - w : a.x, y = c.y < a.y ? a.y - h : a.y
        return CGRect(x: x, y: y, width: w, height: h)
    }

    /// Apply the chosen ratio to the current crop box, keeping its center.
    func reshapeCrop() {
        guard let ratio = editor.cropAspect else { return }
        let base = state.canvas
        var c = pendingCrop ?? base.insetBy(dx: base.width * 0.05, dy: base.height * 0.05)
        var w = c.width, h = c.height
        if w / h > ratio { w = h * ratio } else { h = w / ratio }
        c = CGRect(x: c.midX - w / 2, y: c.midY - h / 2, width: w, height: h)
        pendingCrop = SelectionGeometry.clampMove(c, into: base).intersection(base)
        needsDisplay = true
    }

    // MARK: Text editing

    func beginTextEditing(_ id: UUID, isNew: Bool = false) {
        commitTextEditing()
        guard let a = state.annotations.first(where: { $0.id == id }) else { return }
        editor.beginChange()
        editingTextID = id
        let k = fit.k
        let tv = NSTextView(frame: .zero)
        tv.isRichText = false
        tv.drawsBackground = false
        tv.allowsUndo = false
        tv.isAutomaticQuoteSubstitutionEnabled = false
        tv.isAutomaticSpellingCorrectionEnabled = false
        tv.font = NSFont(descriptor: a.font.fontDescriptor, size: a.fontSize * k) ?? NSFont.systemFont(ofSize: a.fontSize * k, weight: .bold)
        tv.textColor = a.textForeground
        tv.insertionPointColor = tv.textColor ?? .white
        tv.string = a.text
        tv.textContainerInset = NSSize(width: 0, height: 0)
        tv.textContainer?.lineFragmentPadding = 0
        tv.delegate = self
        tv.wantsLayer = true
        if a.textStyle.isBoxed {
            // Close to the final look while typing.
            let bg: NSColor
            switch a.textStyle {
            case .pill: bg = a.color
            case .highlight: bg = a.color.withAlphaComponent(0.55)
            case .typewriter: bg = NSColor(white: 0.98, alpha: 1)
            default: bg = (a.color.contrastingText == .white ? NSColor.white : NSColor(white: 0.1, alpha: 1)).withAlphaComponent(0.92)
            }
            tv.layer?.backgroundColor = bg.cgColor
            tv.layer?.cornerRadius = a.fontSize * 0.35 * k
        } else {
            tv.layer?.backgroundColor = NSColor.black.withAlphaComponent(0.25).cgColor
            tv.layer?.cornerRadius = 3
        }
        addSubview(tv)
        textView = tv
        layoutTextView()
        window?.makeFirstResponder(tv)
        tv.selectAll(nil)
        needsDisplay = true
    }

    private func layoutTextView() {
        guard let tv = textView, let id = editingTextID, let a = state.annotations.first(where: { $0.id == id }) else { return }
        var b = a
        b.text = tv.string
        let k = fit.k
        let size = b.textSize
        let origin = viewPoint(CGPoint(x: a.start.x + a.textPadding, y: a.start.y + a.textPadding))
        tv.frame = CGRect(x: origin.x, y: origin.y,
                          width: max(20, (size.width - a.textPadding * 2) * k + 8), height: max(a.fontSize * k * 1.25, (size.height - a.textPadding * 2) * k + 2))
    }

    func textDidChange(_ notification: Notification) { layoutTextView() }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(cancelOperation(_:)) {
            commitTextEditing()
            window?.makeFirstResponder(self)
            return true
        }
        return false
    }

    func commitTextEditing() {
        guard let tv = textView, let id = editingTextID else { return }
        let text = tv.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "" : tv.string
        tv.removeFromSuperview()
        textView = nil
        editingTextID = nil
        if let i = state.annotations.firstIndex(where: { $0.id == id }) {
            if text.isEmpty {
                editor.state.annotations.remove(at: i)
                if selection == id { selection = nil }
            } else if editor.state.annotations[i].text != text {
                editor.state.annotations[i].text = text
                editor.growCanvas(toFit: editor.state.annotations[i])
            }
        }
        editor.endChange()
        needsDisplay = true
    }

    var isEditingText: Bool { textView != nil }

    override func layout() {
        super.layout()
        layoutTextView()
    }

    // MARK: Drop an image in to combine

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        sender.draggingSource as? NSView === self ? [] : .copy
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        let pb = sender.draggingPasteboard
        if let urls = pb.readObjects(forClasses: [NSURL.self], options: [.urlReadingContentsConformToTypes: ["public.image"]]) as? [URL],
           let url = urls.first, let c = Capture.load(from: url) {
            editor.addImage(c.image, imageScale: c.scale)
            return true
        }
        if let img = NSImage(pasteboard: pb), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            editor.addImage(cg, imageScale: CGFloat(cg.width) / max(1, img.size.width))
            return true
        }
        return false
    }
}
