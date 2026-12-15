import AppKit
import ShotterCore

/// The annotation editor window.
final class AnnotateWindowController: NSWindowController, NSWindowDelegate {
    private static var open: [AnnotateWindowController] = []
    static var openCount: Int { open.count }
    static var frames: [NSRect] { open.compactMap { $0.window?.frame } }
    /// The editor in front, for menu items that act on it.
    static var front: AnnotateWindowController? {
        open.first { $0.window?.isKeyWindow == true } ?? open.last
    }

    @discardableResult
    static func open(_ capture: Capture, state: EditorState? = nil, projectURL: URL? = nil) -> AnnotateWindowController {
        let c = AnnotateWindowController(capture: capture)
        if let state {
            c.state = state
            c.projectURL = projectURL
            c.window?.representedURL = projectURL
            c.backgroundPanel.sync()
            c.updateStylePopup()
            // A project with a background reopens with its controls showing.
            if state.background.enabled { c.toggleBackgroundPanel() }
        }
        open.append(c)
        AppPolicy.windowOpened()
        c.showWindow(nil)
        NSApp.bringForward(c.window)
        c.window?.makeFirstResponder(c.canvas)
        return c
    }

    let capture: Capture
    let renderer: Renderer
    var state: EditorState { didSet { canvas.needsDisplay = true; updateInfo() } }
    private let undoStack = UndoManager()
    private var pendingChange: EditorState?
    /// The .shotter file this editor was opened from or last saved to.
    private var projectURL: URL?

    private(set) var tool: Tool = .arrow
    /// Width / height the crop box keeps, or nil for free.
    private(set) var cropAspect: CGFloat?
    private var cropAspectIndex = 0
    private var cropAspectChoices: [(String, CGFloat?)] {
        [("Freeform", nil), ("Original", state.canvas.width / max(1, state.canvas.height)),
         ("Square", 1), ("16:9", 16 / 9), ("4:3", 4 / 3), ("3:2", 3 / 2), ("9:16", 9 / 16), ("3:4", 3 / 4)]
    }
    private var colorIndex: Int { didSet { UserDefaults.standard.set(colorIndex, forKey: "Editor.ColorIndex") } }
    private var customColor: NSColor?
    private var sizeIndex: Int { didSet { UserDefaults.standard.set(sizeIndex, forKey: "Editor.SizeIndex") } }
    private var arrowStyle = ArrowStyle(rawValue: UserDefaults.standard.string(forKey: "Editor.ArrowStyle") ?? "") ?? .tapered
    private var textStyle = TextStyle(rawValue: UserDefaults.standard.string(forKey: "Editor.TextStyle") ?? "") ?? .outlined
    private var redactStyle = RedactStyle(rawValue: UserDefaults.standard.string(forKey: "Editor.RedactStyle") ?? "") ?? .pixelate
    private var counterStyle = CounterStyle(rawValue: UserDefaults.standard.string(forKey: "Editor.CounterStyle") ?? "") ?? .numbers
    private var redactStrength = UserDefaults.standard.object(forKey: "Editor.RedactStrength") as? Double ?? 0.5
    private var spotlightStrength = UserDefaults.standard.object(forKey: "Editor.SpotlightStrength") as? Double ?? 0.5

    private(set) var canvas: CanvasView!
    private var toolButtons: [Tool: NSButton] = [:]
    private var swatches: [SwatchButton] = []
    private var colorWell: NSColorWell!
    private var favoritesStack: NSStackView!
    private var favoriteSwatches: [SwatchButton] = []
    private var favoritesObserver: Any?
    private var sizeControl: NSSegmentedControl!
    private var stylePopup: NSPopUpButton!
    private var strengthSlider: NSSlider!
    private var counterStartField: NSTextField!
    private var counterStartStepper: NSStepper!
    private var counterStartBox: NSStackView!
    private var infoLabel: NSTextField!
    private var backgroundPanel: BackgroundPanel!
    private var backgroundButton: NSButton!

    init(capture: Capture) {
        self.capture = capture
        renderer = Renderer(scale: capture.scale)
        state = EditorState(base: capture.image, canvas: CGRect(x: 0, y: 0, width: capture.image.width, height: capture.image.height))
        colorIndex = UserDefaults.standard.object(forKey: "Editor.ColorIndex") as? Int ?? 0
        sizeIndex = UserDefaults.standard.object(forKey: "Editor.SizeIndex") as? Int ?? 1

        let screen = NSScreen.main?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let pt = capture.pointSize
        let chromeH: CGFloat = 52 + 48 + 28
        let w = min(max(pt.width + 80, 760), screen.width * 0.9)
        let h = min(max(pt.height + chromeH + 60, 480), screen.height * 0.9)
        let win = EditorWindow(contentRect: NSRect(x: 0, y: 0, width: w, height: h),
                               styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView],
                               backing: .buffered, defer: false)
        win.titlebarAppearsTransparent = true
        win.titleVisibility = .hidden
        win.title = "Shotter — Annotate"
        win.minSize = NSSize(width: 720, height: 420)
        win.isReleasedWhenClosed = false
        win.appearance = NSAppearance(named: .darkAqua)
        super.init(window: win)
        win.delegate = self
        buildUI()
        // Wide enough for the toolbar's essentials, never wider than the screen.
        win.minSize.width = min(essentialToolbarWidth(), screen.width)
        if win.frame.width < win.minSize.width { win.setContentSize(NSSize(width: win.minSize.width, height: h)) }
        if win.frame.width > screen.width { win.setContentSize(NSSize(width: screen.width, height: h)) }
        fitToolbar()
        win.center()
        setTool(Tool(rawValue: UserDefaults.standard.string(forKey: "Editor.Tool") ?? "") ?? .arrow)
        updateInfo()
    }

    required init?(coder: NSCoder) { fatalError() }

    // MARK: UI

    private func buildUI() {
        guard let content = window?.contentView else { return }
        canvas = CanvasView(editor: self)

        // Top bar: tools, colors, size, style, background, undo/redo.
        let top = NSStackView()
        top.orientation = .horizontal
        top.spacing = 2
        top.edgeInsets = NSEdgeInsets(top: 0, left: 78, bottom: 0, right: 12) // clear the traffic lights
        let tools: [Tool] = [.select, .arrow, .rectangle, .filledRectangle, .ellipse, .line, .text, .pencil, .highlighter, .counter, .redact, .spotlight, .crop]
        for t in tools {
            let b = NSButton(image: NSImage(systemSymbolName: t.symbol, accessibilityDescription: t.title)!, target: self, action: #selector(toolClicked(_:)))
            b.setButtonType(.pushOnPushOff)
            b.bezelStyle = .texturedRounded
            b.isBordered = true
            b.toolTip = "\(t.title) (\(String(t.key).uppercased()))"
            b.setAccessibilityLabel(t.title)
            b.identifier = NSUserInterfaceItemIdentifier("tool.\(t.rawValue)")
            b.widthAnchor.constraint(equalToConstant: 32).isActive = true
            toolButtons[t] = b
            top.addArrangedSubview(b)
            if t == .select || t == .crop { top.setCustomSpacing(10, after: b) }
        }
        top.addArrangedSubview(separator())

        for (i, c) in Palette.colors.enumerated() {
            let s = SwatchButton(color: c) { [weak self] in self?.pickColor(i) }
            s.toolTip = "Color"
            swatches.append(s)
            top.addArrangedSubview(s)
        }
        colorWell = NSColorWell(style: .minimal)
        colorWell.target = self
        colorWell.action = #selector(customColorPicked(_:))
        colorWell.toolTip = "Custom color"
        colorWell.widthAnchor.constraint(equalToConstant: 30).isActive = true
        top.addArrangedSubview(colorWell)
        let picker = NSButton(image: NSImage(systemSymbolName: "eyedropper", accessibilityDescription: "Pick a color from the screen")!,
                              target: self, action: #selector(pickScreenColor(_:)))
        picker.bezelStyle = .texturedRounded
        picker.isBordered = false
        picker.toolTip = "Pick a color from the screen (I)"
        picker.widthAnchor.constraint(equalToConstant: 22).isActive = true
        top.addArrangedSubview(picker)
        favoritesStack = NSStackView()
        favoritesStack.spacing = 0
        top.addArrangedSubview(favoritesStack)
        let addFav = NSButton(image: NSImage(systemSymbolName: "star", accessibilityDescription: "Save color")!,
                              target: self, action: #selector(addFavoriteColor(_:)))
        addFav.isBordered = false
        addFav.toolTip = "Save the current color to your favorites (right-click a favorite to remove it)"
        addFav.widthAnchor.constraint(equalToConstant: 20).isActive = true
        top.addArrangedSubview(addFav)
        rebuildFavorites()
        favoritesObserver = NotificationCenter.default.addObserver(forName: FavoriteColors.changed, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.rebuildFavorites() }
        }
        top.addArrangedSubview(separator())

        sizeControl = NSSegmentedControl(labels: ["S", "M", "L"], trackingMode: .selectOne, target: self, action: #selector(sizeChanged(_:)))
        sizeControl.selectedSegment = sizeIndex
        sizeControl.toolTip = "Size"
        top.addArrangedSubview(sizeControl)

        stylePopup = NSPopUpButton(frame: .zero, pullsDown: false)
        stylePopup.target = self
        stylePopup.action = #selector(styleChanged(_:))
        stylePopup.widthAnchor.constraint(equalToConstant: 130).isActive = true
        top.addArrangedSubview(stylePopup)

        // Strength for redaction and spotlight dimming.
        strengthSlider = NSSlider(value: 0.5, minValue: 0, maxValue: 1, target: self, action: #selector(strengthChanged(_:)))
        strengthSlider.isContinuous = true
        strengthSlider.controlSize = .small
        strengthSlider.widthAnchor.constraint(equalToConstant: 90).isActive = true
        strengthSlider.setAccessibilityIdentifier("editor.strength")
        top.addArrangedSubview(strengthSlider)

        // Where counters start.
        let startLabel = NSTextField(labelWithString: "Start")
        startLabel.textColor = .secondaryLabelColor
        startLabel.font = .systemFont(ofSize: 11)
        counterStartField = NSTextField(string: "1")
        counterStartField.alignment = .center
        counterStartField.widthAnchor.constraint(equalToConstant: 34).isActive = true
        counterStartField.target = self
        counterStartField.action = #selector(counterStartEdited(_:))
        counterStartStepper = NSStepper()
        counterStartStepper.minValue = 1
        counterStartStepper.maxValue = 999
        counterStartStepper.integerValue = 1
        counterStartStepper.target = self
        counterStartStepper.action = #selector(counterStartStepped(_:))
        counterStartBox = NSStackView(views: [startLabel, counterStartField, counterStartStepper])
        counterStartBox.spacing = 3
        counterStartBox.toolTip = "First counter number"
        top.addArrangedSubview(counterStartBox)

        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        top.addArrangedSubview(spacer)

        backgroundButton = NSButton(title: "Background", image: NSImage(systemSymbolName: "square.on.square.squareshape.controlhandles", accessibilityDescription: nil) ?? NSImage(),
                                    target: self, action: #selector(toggleBackgroundPanelAction))
        backgroundButton.setButtonType(.pushOnPushOff)
        backgroundButton.bezelStyle = .texturedRounded
        backgroundButton.toolTip = "Background (B)"
        top.addArrangedSubview(backgroundButton)
        let undoB = NSButton(image: NSImage(systemSymbolName: "arrow.uturn.backward", accessibilityDescription: "Undo")!, target: self, action: #selector(undo(_:)))
        undoB.bezelStyle = .texturedRounded
        undoB.toolTip = "Undo (⌘Z)"
        let redoB = NSButton(image: NSImage(systemSymbolName: "arrow.uturn.forward", accessibilityDescription: "Redo")!, target: self, action: #selector(redo(_:)))
        redoB.bezelStyle = .texturedRounded
        redoB.toolTip = "Redo (⇧⌘Z)"
        top.addArrangedSubview(undoB)
        top.addArrangedSubview(redoB)
        // A narrow window drops the extras rather than clipping the bar:
        // favorites first, then the eyedropper and color well, then the
        // last swatches (see fitToolbar).
        top.setClippingResistancePriority(.defaultLow, for: .horizontal)
        top.detachesHiddenViews = true
        optionalToolbarItems = [favoritesStack, addFav, picker, colorWell] + swatches.suffix(4).reversed()
        topBar = top

        // Bottom bar: drag handle, info, actions.
        let bottom = NSStackView()
        bottom.orientation = .horizontal
        bottom.spacing = 8
        bottom.edgeInsets = NSEdgeInsets(top: 0, left: 12, bottom: 0, right: 12)
        let drag = DragHandleView { [weak self] in self?.exportedFileURL() }
        drag.onDragEnded = { [weak self] dropped in if dropped { self?.closeAfterExport() } }
        bottom.addArrangedSubview(drag)
        infoLabel = NSTextField(labelWithString: "")
        infoLabel.textColor = .secondaryLabelColor
        infoLabel.font = .monospacedDigitSystemFont(ofSize: 11, weight: .regular)
        bottom.addArrangedSubview(infoLabel)
        let spacer2 = NSView()
        spacer2.setContentHuggingPriority(.init(1), for: .horizontal)
        bottom.addArrangedSubview(spacer2)
        let rotate = NSButton(image: NSImage(systemSymbolName: "rotate.right", accessibilityDescription: "Rotate")!, target: self, action: #selector(rotateRight(_:)))
        rotate.bezelStyle = .texturedRounded
        rotate.toolTip = "Rotate right (⌘R)"
        let ocr = NSButton(title: "Copy Text", target: self, action: #selector(copyText(_:)))
        ocr.bezelStyle = .texturedRounded
        ocr.toolTip = "Recognize text in the image and copy it (⌘⇧T)"
        let pin = NSButton(title: "Pin", target: self, action: #selector(pinImage(_:)))
        pin.bezelStyle = .texturedRounded
        pin.toolTip = "Pin to screen (⌘P)"
        let save = NSButton(title: "Save", target: self, action: #selector(saveDocument(_:)))
        save.bezelStyle = .texturedRounded
        save.toolTip = "Save As… (⌘S). Hold ⌥ to save straight to your folder."
        let copy = NSButton(title: "Copy", target: self, action: #selector(copyImageAndClose(_:)))
        copy.bezelStyle = .texturedRounded
        copy.keyEquivalent = ""
        copy.toolTip = "Copy and close (⌘⇧C, or ⌘C with nothing selected)"
        [rotate, ocr, pin, save, copy].forEach { bottom.addArrangedSubview($0) }

        backgroundPanel = BackgroundPanel(editor: self)
        backgroundPanel.isHidden = true

        for v in [top, canvas!, bottom, backgroundPanel!] as [NSView] {
            v.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(v)
        }
        NSLayoutConstraint.activate([
            top.topAnchor.constraint(equalTo: content.topAnchor, constant: 0),
            top.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            top.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            top.heightAnchor.constraint(equalToConstant: 52),
            canvas.topAnchor.constraint(equalTo: top.bottomAnchor),
            canvas.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            canvas.trailingAnchor.constraint(equalTo: backgroundPanel.leadingAnchor),
            canvas.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            backgroundPanel.topAnchor.constraint(equalTo: top.bottomAnchor),
            backgroundPanel.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            backgroundPanel.bottomAnchor.constraint(equalTo: bottom.topAnchor),
            bottom.leadingAnchor.constraint(equalTo: content.leadingAnchor),
            bottom.trailingAnchor.constraint(equalTo: content.trailingAnchor),
            bottom.bottomAnchor.constraint(equalTo: content.bottomAnchor),
            bottom.heightAnchor.constraint(equalToConstant: 48),
        ])
        backgroundPanelWidth = backgroundPanel.widthAnchor.constraint(equalToConstant: 0)
        backgroundPanelWidth.isActive = true
        updateSwatches()
    }

    private var backgroundPanelWidth: NSLayoutConstraint!
    private var topBar: NSStackView!
    private var optionalToolbarItems: [NSView] = []
    private var autoHiddenItems: [NSView] = []

    /// What the top bar needs for the items now showing.
    private func toolbarWidth() -> CGFloat {
        guard let top = topBar else { return 0 }
        let shown = top.arrangedSubviews.filter { !$0.isHidden }
        let items = shown.reduce(0) { $0 + $1.fittingSize.width }
        return top.edgeInsets.left + top.edgeInsets.right + items + top.spacing * CGFloat(max(0, shown.count - 1))
    }

    /// Show as many optional toolbar items as the window width allows.
    func fitToolbar() {
        guard topBar != nil, let width = window?.contentView?.bounds.width else { return }
        autoHiddenItems.forEach { $0.isHidden = false }
        autoHiddenItems = []
        for v in optionalToolbarItems where toolbarWidth() > width {
            guard !v.isHidden else { continue }
            v.isHidden = true
            autoHiddenItems.append(v)
        }
    }

    /// The narrowest the window can be with every optional item dropped,
    /// with room for the widest per-tool controls (the style menu plus the
    /// strength slider or the counter start field).
    private func essentialToolbarWidth() -> CGFloat {
        let perTool: [NSView] = [stylePopup, strengthSlider, counterStartBox].compactMap { $0 }
        let shown = (optionalToolbarItems + perTool).filter { !$0.isHidden }
        shown.forEach { $0.isHidden = true }
        defer { shown.forEach { $0.isHidden = false } }
        let gap = topBar?.spacing ?? 0
        let widest = stylePopup.fittingSize.width + gap
            + max(strengthSlider.fittingSize.width, counterStartBox.fittingSize.width) + gap
        return toolbarWidth() + widest
    }

    func windowDidResize(_ notification: Notification) { fitToolbar() }

    private func separator() -> NSView {
        let v = NSBox()
        v.boxType = .separator
        v.widthAnchor.constraint(equalToConstant: 12).isActive = true
        return v
    }

    private func updateInfo() {
        guard infoLabel != nil else { return }
        let (size, _) = renderer.layout(state)
        let s = renderer.scale
        let zoom = canvas.map { "  ·  \($0.zoomPercent)%" } ?? ""
        infoLabel.stringValue = "\(Int(size.width / s)) × \(Int(size.height / s)) pt" + (s > 1 ? "  @\(Int(s))x" : "") + zoom
    }

    func zoomChanged() { updateInfo() }

    @objc func zoomIn(_ sender: Any?) { canvas.zoom(by: 1.25) }
    @objc func zoomOut(_ sender: Any?) { canvas.zoom(by: 0.8) }
    @objc func zoomToFit(_ sender: Any?) { canvas.zoomToFit() }
    @objc func zoomToActualSize(_ sender: Any?) { canvas.zoomToActualSize() }

    // MARK: Tool settings

    var currentColor: NSColor { customColor ?? Palette.colors[min(colorIndex, Palette.colors.count - 1)] }

    private var lineWidth: CGFloat { [3, 5, 9][sizeIndex] * renderer.scale }
    private var fontSize: CGFloat { [16, 24, 36][sizeIndex] * renderer.scale }

    func newAnnotation(kind: Annotation.Kind, at p: CGPoint) -> Annotation {
        var color = currentColor
        var width = lineWidth
        if kind == .highlighter {
            // Highlighter defaults to yellow unless the user picked a color.
            if customColor == nil && colorIndex == 0 { color = Palette.highlighter }
            width = lineWidth * 4.5
        }
        if kind == .counter { width = lineWidth * 1.4 }
        var a = Annotation(kind: kind, color: color, lineWidth: width, points: kind.isFreehandKind ? [p] : [p, p])
        a.arrowStyle = arrowStyle
        a.textStyle = textStyle
        a.redactStyle = redactStyle
        a.counterStyle = counterStyle
        a.strength = kind == .spotlight ? spotlightStrength : redactStrength
        a.fontSize = fontSize
        return a
    }

    /// Text lines in the base image, found once when the highlighter is
    /// first picked, so strokes can snap to them.
    private(set) var textLines: [CGRect] = []
    private var textLinesFor: ObjectIdentifier?

    private func loadTextLines() {
        let base = state.base
        let id = ObjectIdentifier(base)
        guard textLinesFor != id else { return }
        textLinesFor = id
        Task { @MainActor in
            let boxes = await TextRecognizer.lineBoxes(base)
            if ObjectIdentifier(self.state.base) == id { self.textLines = boxes }
        }
    }

    /// A roughly horizontal highlighter stroke over a line of text becomes
    /// a straight bar exactly as tall as the text, as in CleanShot.
    func snapHighlighter(_ a: Annotation) -> Annotation {
        guard a.kind == .highlighter, a.points.count >= 2, !textLines.isEmpty else { return a }
        let xs = a.points.map(\.x), ys = a.points.map(\.y)
        guard let minX = xs.min(), let maxX = xs.max(), let minY = ys.min(), let maxY = ys.max() else { return a }
        let width = maxX - minX
        guard width > a.lineWidth, maxY - minY < max(a.lineWidth, width * 0.25) else { return a }
        let midY = ys.reduce(0, +) / CGFloat(ys.count)
        let stroke = CGRect(x: minX, y: midY - a.lineWidth / 2, width: width, height: a.lineWidth)
        let hits = textLines.filter { line in
            line.insetBy(dx: 0, dy: -line.height * 0.25).contains(CGPoint(x: line.midX, y: midY))
                && line.minX < stroke.maxX && line.maxX > stroke.minX
        }
        guard let first = hits.min(by: { abs($0.midY - midY) < abs($1.midY - midY) }) else { return a }
        // Lines on the same row (Vision may split them) are joined.
        let row = hits.filter { abs($0.midY - first.midY) < first.height * 0.4 }.reduce(first) { $0.union($1) }
        var out = a
        let pad = row.height * 0.12
        out.lineWidth = row.height + pad * 2
        out.points = [CGPoint(x: max(minX, row.minX - pad), y: row.midY), CGPoint(x: min(maxX, row.maxX + pad), y: row.midY)]
        return out
    }

    func setTool(_ t: Tool) {
        if t == .highlighter { loadTextLines() }
        canvas?.commitTextEditing()
        if tool == .crop && t != .crop { canvas?.applyCrop() }
        tool = t
        UserDefaults.standard.set(t.rawValue, forKey: "Editor.Tool")
        for (k, b) in toolButtons { b.state = k == t ? .on : .off }
        if t == .crop { canvas?.selection = nil }
        updateStylePopup()
        canvas?.needsDisplay = true
    }

    @objc private func toolClicked(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue.replacingOccurrences(of: "tool.", with: ""), let t = Tool(rawValue: id) else { return }
        setTool(t)
        window?.makeFirstResponder(canvas)
    }

    private func pickColor(_ i: Int) {
        colorIndex = i
        customColor = nil
        updateSwatches()
        applyToSelection { $0.color = Palette.colors[i] }
        window?.makeFirstResponder(canvas)
    }

    @objc private func customColorPicked(_ sender: NSColorWell) {
        customColor = sender.color
        updateSwatches()
        applyToSelection { $0.color = sender.color }
    }

    private func updateSwatches() {
        for (i, s) in swatches.enumerated() { s.isSelected = customColor == nil && i == colorIndex }
        for s in favoriteSwatches { s.isSelected = customColor.map { $0.isClose(to: s.color) } ?? false }
    }

    private func setCustomColor(_ c: NSColor) {
        customColor = c
        colorWell.color = c
        updateSwatches()
        applyToSelection { $0.color = c }
    }

    @objc func pickScreenColor(_ sender: Any?) {
        ColorPicker.pick { [weak self] c in
            self?.setCustomColor(c)
            self?.window?.makeKeyAndOrderFront(nil)
            self?.window?.makeFirstResponder(self?.canvas)
        }
    }

    @objc private func addFavoriteColor(_ sender: Any?) {
        FavoriteColors.add(currentColor)
        window?.makeFirstResponder(canvas)
    }

    private func rebuildFavorites() {
        favoriteSwatches.forEach { $0.removeFromSuperview() }
        favoriteSwatches = FavoriteColors.all.map { c in
            let s = SwatchButton(color: c) { [weak self] in self?.setCustomColor(c); self?.window?.makeFirstResponder(self?.canvas) }
            s.toolTip = "\(c.hexString) (favorite)"
            s.onRemove = { FavoriteColors.remove(c) }
            return s
        }
        favoriteSwatches.forEach { favoritesStack.addArrangedSubview($0) }
        updateSwatches()
    }

    @objc private func sizeChanged(_ sender: NSSegmentedControl) {
        sizeIndex = sender.selectedSegment
        let w = lineWidth, f = fontSize
        applyToSelection { a in
            switch a.kind {
            case .text: a.fontSize = f
            case .highlighter: a.lineWidth = w * 4.5
            case .counter: a.lineWidth = w * 1.4
            default: a.lineWidth = w
            }
        }
        window?.makeFirstResponder(canvas)
    }

    /// The style popup shows options for the current tool (or selection).
    fileprivate func updateStylePopup() {
        guard let stylePopup else { return }
        stylePopup.removeAllItems()
        let kind = selectedAnnotation?.kind ?? tool.kind
        if tool == .crop {
            cropAspectChoices.forEach { stylePopup.addItem(withTitle: $0.0) }
            stylePopup.selectItem(at: cropAspectIndex)
            stylePopup.isHidden = false
            strengthSlider?.isHidden = true
            counterStartBox?.isHidden = true
            fitToolbar()
            return
        }
        switch kind {
        case .arrow?:
            ArrowStyle.allCases.forEach { stylePopup.addItem(withTitle: $0.title) }
            stylePopup.selectItem(at: ArrowStyle.allCases.firstIndex(of: selectedAnnotation?.arrowStyle ?? arrowStyle)!)
            stylePopup.isHidden = false
        case .text?:
            TextStyle.allCases.forEach { stylePopup.addItem(withTitle: $0.title) }
            stylePopup.selectItem(at: TextStyle.allCases.firstIndex(of: selectedAnnotation?.textStyle ?? textStyle)!)
            stylePopup.isHidden = false
        case .redact?:
            RedactStyle.allCases.forEach { stylePopup.addItem(withTitle: $0.title) }
            stylePopup.selectItem(at: RedactStyle.allCases.firstIndex(of: selectedAnnotation?.redactStyle ?? redactStyle)!)
            stylePopup.isHidden = false
        case .counter?:
            ["1, 2, 3", "A, B, C", "I, II, III"].forEach { stylePopup.addItem(withTitle: $0) }
            stylePopup.selectItem(at: CounterStyle.allCases.firstIndex(of: selectedAnnotation?.counterStyle ?? counterStyle)!)
            stylePopup.isHidden = false
        default:
            stylePopup.isHidden = true
        }
        let redactLike = kind == .redact || kind == .spotlight
        strengthSlider?.isHidden = !redactLike
        if redactLike {
            let blackout = (selectedAnnotation?.redactStyle ?? redactStyle) == .blackout && kind == .redact
            strengthSlider.isEnabled = !blackout
            strengthSlider.doubleValue = Double(selectedAnnotation?.strength ?? CGFloat(kind == .spotlight ? spotlightStrength : redactStrength))
            strengthSlider.toolTip = kind == .spotlight ? "How dark the rest gets" : "Strength"
        }
        counterStartBox?.isHidden = kind != .counter
        fitToolbar()
        counterStartField?.integerValue = state.counterStart
        counterStartStepper?.integerValue = state.counterStart
    }

    @objc private func strengthChanged(_ sender: NSSlider) {
        let v = sender.doubleValue
        let kind = selectedAnnotation?.kind ?? tool.kind
        if kind == .spotlight {
            spotlightStrength = v
            UserDefaults.standard.set(v, forKey: "Editor.SpotlightStrength")
        } else {
            redactStrength = v
            UserDefaults.standard.set(v, forKey: "Editor.RedactStrength")
        }
        guard let id = canvas.selection, let i = state.annotations.firstIndex(where: { $0.id == id }) else { return }
        // One undo step per slider drag.
        beginChange()
        state.annotations[i].strength = CGFloat(v)
        if NSApp.currentEvent?.type == .leftMouseUp || NSApp.currentEvent?.type != .leftMouseDragged { endChange() }
    }

    @objc private func counterStartEdited(_ sender: NSTextField) { setCounterStart(sender.integerValue) }
    @objc private func counterStartStepped(_ sender: NSStepper) { setCounterStart(sender.integerValue) }

    private func setCounterStart(_ n: Int) {
        let v = max(1, min(999, n))
        counterStartField.integerValue = v
        counterStartStepper.integerValue = v
        guard v != state.counterStart else { return }
        pushUndo()
        state.counterStart = v
        window?.makeFirstResponder(canvas)
    }

    @objc private func styleChanged(_ sender: NSPopUpButton) {
        let i = sender.indexOfSelectedItem
        if tool == .crop {
            cropAspectIndex = i
            cropAspect = cropAspectChoices[i].1
            canvas.reshapeCrop()
            window?.makeFirstResponder(canvas)
            return
        }
        let kind = selectedAnnotation?.kind ?? tool.kind
        switch kind {
        case .arrow?:
            arrowStyle = ArrowStyle.allCases[i]
            UserDefaults.standard.set(arrowStyle.rawValue, forKey: "Editor.ArrowStyle")
            applyToSelection { $0.arrowStyle = ArrowStyle.allCases[i] }
        case .text?:
            textStyle = TextStyle.allCases[i]
            UserDefaults.standard.set(textStyle.rawValue, forKey: "Editor.TextStyle")
            applyToSelection { $0.textStyle = TextStyle.allCases[i] }
        case .redact?:
            redactStyle = RedactStyle.allCases[i]
            UserDefaults.standard.set(redactStyle.rawValue, forKey: "Editor.RedactStyle")
            applyToSelection { $0.redactStyle = RedactStyle.allCases[i] }
            updateStylePopup()
        case .counter?:
            counterStyle = CounterStyle.allCases[i]
            UserDefaults.standard.set(counterStyle.rawValue, forKey: "Editor.CounterStyle")
            applyToSelection { $0.counterStyle = CounterStyle.allCases[i] }
        default: break
        }
        window?.makeFirstResponder(canvas)
    }

    var selectedAnnotation: Annotation? {
        guard let id = canvas?.selection else { return nil }
        return state.annotations.first { $0.id == id }
    }

    private func applyToSelection(_ change: (inout Annotation) -> Void) {
        guard let id = canvas.selection, let i = state.annotations.firstIndex(where: { $0.id == id }) else { return }
        pushUndo()
        change(&state.annotations[i])
        renderer.invalidate(id)
    }

    func selectionChanged() {
        updateStylePopup()
        if let a = selectedAnnotation {
            if let i = Palette.colors.firstIndex(where: { $0.isClose(to: a.color) }) { colorIndex = i; customColor = nil }
            updateSwatches()
        }
    }

    // MARK: Undo

    func pushUndo() {
        let old = state
        undoStack.registerUndo(withTarget: self) { $0.restore(old) }
    }

    /// Start a change that spans several events (a drag, a text edit).
    func beginChange() { if pendingChange == nil { pendingChange = state } }

    /// Finish it: registers undo only if something actually changed.
    func endChange() {
        guard let old = pendingChange else { return }
        pendingChange = nil
        if Self.fingerprint(old) != Self.fingerprint(state) {
            undoStack.registerUndo(withTarget: self) { $0.restore(old) }
        }
    }

    private func restore(_ s: EditorState) {
        canvas.commitTextEditing()
        let current = state
        undoStack.registerUndo(withTarget: self) { $0.restore(current) }
        state = s
        if let id = canvas.selection, !s.annotations.contains(where: { $0.id == id }) { canvas.selection = nil }
        s.annotations.forEach { renderer.invalidate($0.id) }
        backgroundPanel.sync()
    }

    private static func fingerprint(_ s: EditorState) -> String {
        var out = "\(s.canvas)|\(s.background)|\(s.counterStart)|\(s.base.width)x\(s.base.height)|\(ObjectIdentifier(s.base))"
        for a in s.annotations {
            out += "|\(a.id)\(a.points)\(a.text)\(a.color)\(a.lineWidth)\(a.fontSize)\(a.arrowStyle)\(a.textStyle)\(a.redactStyle)\(a.counterStyle)\(a.strength)"
        }
        return out
    }

    @objc func undo(_ sender: Any?) { canvas.commitTextEditing(); if undoStack.canUndo { undoStack.undo() } }
    @objc func redo(_ sender: Any?) { if undoStack.canRedo { undoStack.redo() } }

    func windowWillReturnUndoManager(_ window: NSWindow) -> UndoManager? { undoStack }

    // MARK: Canvas growth & images

    /// Drawing past the edge grows the canvas (with transparency), as in CleanShot.
    func growCanvas(toFit a: Annotation, margin points: CGFloat = 8) {
        guard a.kind != .redact, a.kind != .spotlight else { return }
        let b = a.bounds.integral
        guard !state.canvas.contains(b) else { return }
        let margin = points * renderer.scale
        state.canvas = state.canvas.union(b.insetBy(dx: -margin, dy: -margin)).integral
    }

    /// Add another image (dropped, pasted, opened or a new capture) below
    /// the current canvas; the canvas grows to fit.
    func addImage(_ img: CGImage, imageScale: CGFloat) {
        let k = renderer.scale / max(1, imageScale)
        let w = CGFloat(img.width) * k, h = CGFloat(img.height) * k
        let gap = 16 * renderer.scale
        let origin = CGPoint(x: state.canvas.minX, y: state.canvas.maxY + gap)
        var a = Annotation(kind: .image, color: .clear, lineWidth: 0, points: [origin, CGPoint(x: origin.x + w, y: origin.y + h)])
        a.image = img
        pushUndo()
        state.annotations.append(a)
        // Flush with the left edge: no extra transparent strip beside it.
        growCanvas(toFit: a, margin: 0)
        canvas.selection = a.id
    }

    // MARK: Background

    func toggleBackgroundPanel() {
        let show = backgroundPanel.isHidden
        backgroundPanel.isHidden = !show
        backgroundPanelWidth.constant = show ? 250 : 0
        backgroundButton.state = show ? .on : .off
        if show && !state.background.enabled {
            pushUndo()
            state.background.fill = .gradient(0)
        }
        backgroundPanel.sync()
    }

    /// Even out the empty margins around the content: find the plain
    /// border color, measure the content inside it, and trim the canvas so
    /// opposite margins match.
    func autoBalance() {
        guard let content = Self.contentBounds(of: state.base) else {
            Toast.show("Nothing to balance", detail: "The image has no plain margin around its content.")
            return
        }
        let base = CGRect(x: 0, y: 0, width: state.base.width, height: state.base.height)
        let mx = min(content.minX - base.minX, base.maxX - content.maxX)
        let my = min(content.minY - base.minY, base.maxY - content.maxY)
        let balanced = content.insetBy(dx: -mx, dy: -my).integral
        guard balanced != state.canvas.integral else { Toast.show("Already balanced"); return }
        pushUndo()
        state.canvas = balanced
        canvas.selection = nil
        if !state.background.enabled { state.background.fill = .gradient(0) }
        backgroundPanel.sync()
    }

    /// The bounding box of everything that differs from the image's edge
    /// color, or nil when the edges aren't one plain color.
    static func contentBounds(of img: CGImage) -> CGRect? {
        let w = img.width, h = img.height
        guard w > 4, h > 4, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = ctx.data?.assumingMemoryBound(to: UInt8.self) else { return nil }
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        func px(_ x: Int, _ y: Int) -> (Int, Int, Int, Int) {
            let i = (y * w + x) * 4
            return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]), Int(data[i + 3]))
        }
        let corners = [px(0, 0), px(w - 1, 0), px(0, h - 1), px(w - 1, h - 1)]
        let ref = corners[0]
        func same(_ a: (Int, Int, Int, Int), _ b: (Int, Int, Int, Int)) -> Bool {
            abs(a.0 - b.0) + abs(a.1 - b.1) + abs(a.2 - b.2) + abs(a.3 - b.3) <= 24
        }
        guard corners.allSatisfy({ same($0, ref) }) else { return nil }
        var minX = w, minY = h, maxX = -1, maxY = -1
        for y in 0..<h {
            for x in 0..<w where !same(px(x, y), ref) {
                minX = min(minX, x); maxX = max(maxX, x); minY = min(minY, y); maxY = max(maxY, y)
            }
        }
        guard maxX >= minX, maxY >= minY else { return nil }
        // Rows are stored top first, matching document space.
        return CGRect(x: minX, y: minY, width: maxX - minX + 1, height: maxY - minY + 1)
    }

    @objc private func toggleBackgroundPanelAction() { toggleBackgroundPanel(); window?.makeFirstResponder(canvas) }

    // MARK: Output

    func exportImage() -> CGImage? {
        canvas.commitTextEditing()
        return renderer.export(state)
    }

    /// Commit the edited image back into the Capture so files, pins and
    /// the clipboard all get the annotated version.
    private func commitToCapture() -> Capture? {
        guard let img = exportImage() else { NSSound.beep(); return nil }
        let c = Capture(image: img, scale: capture.scale, kind: .annotated)
        return c
    }

    private func exportedFileURL() -> URL? { commitToCapture()?.fileForDragging() }

    @objc func copyImageAndClose(_ sender: Any?) {
        guard let c = commitToCapture() else { return }
        c.copyToClipboard()
        Toast.show("Copied to clipboard")
        closeAfterExport()
    }

    @objc func copy(_ sender: Any?) {
        // ⌘C copies the selected object; with nothing selected, the image.
        if let a = selectedAnnotation {
            AnnotationClipboard.shared.items = [a]
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString("shotter-annotation", forType: AnnotationClipboard.type)
        } else {
            copyImageAndClose(sender)
        }
    }

    @objc func paste(_ sender: Any?) {
        let pb = NSPasteboard.general
        if pb.string(forType: AnnotationClipboard.type) != nil, !AnnotationClipboard.shared.items.isEmpty {
            pushUndo()
            for a in AnnotationClipboard.shared.items {
                let b = a.copyWithNewID(offset: 20 * renderer.scale)
                state.annotations.append(b)
                canvas.selection = b.id
            }
            AnnotationClipboard.shared.items = AnnotationClipboard.shared.items.map { $0.copyWithNewID(offset: 20 * renderer.scale) }
            return
        }
        if let img = NSImage(pasteboard: pb), let cg = img.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            addImage(cg, imageScale: CGFloat(cg.width) / max(1, img.size.width))
        } else { NSSound.beep() }
    }

    @objc func duplicate(_ sender: Any?) {
        guard let a = selectedAnnotation else { NSSound.beep(); return }
        pushUndo()
        let b = a.copyWithNewID(offset: 20 * renderer.scale)
        state.annotations.append(b)
        canvas.selection = b.id
    }

    @objc func delete(_ sender: Any?) { canvas.deleteSelection() }

    @objc override func selectAll(_ sender: Any?) {
        // One selection at a time: select the topmost object.
        canvas.selection = state.annotations.last?.id
    }

    @objc func saveDocument(_ sender: Any?) {
        if NSEvent.modifierFlags.contains(.option) { quickSave(sender); return }
        saveDocumentAs(sender)
    }

    @objc func saveDocumentAs(_ sender: Any?) {
        guard let c = commitToCapture() else { return }
        let panel = NSSavePanel()
        panel.nameFieldStringValue = c.fileName
        panel.directoryURL = Settings.shared.saveFolder
        panel.allowedContentTypes = [Capture.utType(Settings.shared.imageFormat)]
        panel.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let data = c.encoded() else { return }
            do {
                try data.write(to: url)
                Toast.show("Saved", detail: url.lastPathComponent)
                HistoryStore.shared.record(c, savedURL: url)
                self?.closeAfterExport()
            } catch { NSAlert(error: error).runModal() }
        }
    }

    @objc func quickSave(_ sender: Any?) {
        guard let c = commitToCapture(), let url = c.saveToFolder() else { NSSound.beep(); return }
        HistoryStore.shared.record(c, savedURL: url)
        Toast.show("Saved", detail: url.lastPathComponent)
        closeAfterExport()
    }

    @objc func pinImage(_ sender: Any?) {
        guard let c = commitToCapture() else { return }
        PinWindow.pin(c)
    }

    @objc func copyText(_ sender: Any?) {
        guard let img = exportImage() else { return }
        TextRecognizer.recognizeAndCopy(img)
    }

    @objc func addImageFromFile(_ sender: Any?) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let c = Capture.load(from: url) else { return }
            self?.addImage(c.image, imageScale: c.scale)
        }
    }

    @objc func addNewScreenshot(_ sender: Any?) {
        window?.orderOut(nil)
        Task { @MainActor in
            defer { NSApp.bringForward(self.window) }
            guard let c = await CaptureCoordinator.shared.captureAreaForEditor() else { return }
            self.addImage(c.image, imageScale: c.scale)
        }
    }

    // MARK: Rotate & flip (bakes annotations into the image)

    @objc func rotateRight(_ sender: Any?) { transform(rotate: 1) }
    @objc func rotateLeft(_ sender: Any?) { transform(rotate: -1) }
    @objc func flipHorizontal(_ sender: Any?) { transform(flipH: true) }
    @objc func flipVertical(_ sender: Any?) { transform(flipV: true) }

    private func transform(rotate: Int = 0, flipH: Bool = false, flipV: Bool = false) {
        var flat = state
        flat.background = BackgroundSettings()
        guard let img = renderer.export(flat) else { return }
        let w = CGFloat(img.width), h = CGFloat(img.height)
        let outW = rotate != 0 ? h : w, outH = rotate != 0 ? w : h
        guard let ctx = CGContext(data: nil, width: Int(outW), height: Int(outH), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return }
        ctx.translateBy(x: outW / 2, y: outH / 2)
        if rotate != 0 { ctx.rotate(by: CGFloat(-rotate) * .pi / 2) }
        ctx.scaleBy(x: flipH ? -1 : 1, y: flipV ? -1 : 1)
        ctx.draw(img, in: CGRect(x: -w / 2, y: -h / 2, width: w, height: h))
        guard let out = ctx.makeImage() else { return }
        pushUndo()
        let bg = state.background
        state = EditorState(base: out, canvas: CGRect(x: 0, y: 0, width: out.width, height: out.height), background: bg)
        canvas.selection = nil
    }

    // MARK: Project files

    /// Open a .shotter project, ready to keep editing.
    @discardableResult
    static func openProject(at url: URL) -> Bool {
        do {
            let p = try EditorProject.read(from: url)
            guard let s = p.state() else { throw CocoaError(.fileReadCorruptFile) }
            let c = Capture(image: s.base, scale: CGFloat(p.scale), kind: .opened)
            open(c, state: s, projectURL: url)
            return true
        } catch {
            Toast.show("Couldn't open project", detail: url.lastPathComponent)
            NSLog("shotter: project open failed: \(error)")
            return false
        }
    }

    @objc func saveProject(_ sender: Any?) {
        canvas.commitTextEditing()
        guard let project = EditorProject(state: state, scale: renderer.scale) else { NSSound.beep(); return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [EditorProject.utType]
        let base = (projectURL?.deletingPathExtension().lastPathComponent) ?? (capture.fileName as NSString).deletingPathExtension
        panel.nameFieldStringValue = base + "." + EditorProject.fileExtension
        panel.directoryURL = projectURL?.deletingLastPathComponent() ?? Settings.shared.saveFolder
        panel.message = "A project keeps every annotation editable. Open it in Shotter to keep working."
        panel.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .OK, let url = panel.url else { return }
            do {
                try project.write(to: url)
                self?.projectURL = url
                self?.window?.representedURL = url
                Toast.show("Project saved", detail: url.lastPathComponent)
            } catch { NSAlert(error: error).runModal() }
        }
    }

    // MARK: Resize (bakes annotations into the image, like rotate)

    @objc func resizeImage(_ sender: Any?) {
        canvas.commitTextEditing()
        let s = renderer.scale
        let curW = Int(state.canvas.width / s), curH = Int(state.canvas.height / s)
        let alert = NSAlert()
        alert.messageText = "Resize Image"
        alert.informativeText = "Current size: \(curW) × \(curH) pt" + (s > 1 ? " (\(Int(state.canvas.width)) × \(Int(state.canvas.height)) px)" : "")
        let wField = NSTextField(string: "\(curW)"), hField = NSTextField(string: "\(curH)")
        let keep = NSButton(checkboxWithTitle: "Keep proportions", target: nil, action: nil)
        keep.state = .on
        for f in [wField, hField] { f.alignment = .right; f.widthAnchor.constraint(equalToConstant: 70).isActive = true }
        let ratio = Double(curW) / Double(max(1, curH))
        let sync = ResizeFieldSync(w: wField, h: hField, keep: keep, ratio: ratio)
        wField.delegate = sync; hField.delegate = sync
        let grid = NSGridView(views: [[NSTextField(labelWithString: "Width"), wField, NSTextField(labelWithString: "pt")],
                                      [NSTextField(labelWithString: "Height"), hField, NSTextField(labelWithString: "pt")],
                                      [NSGridCell.emptyContentView, keep, NSGridCell.emptyContentView]])
        grid.rowSpacing = 8
        grid.frame = NSRect(x: 0, y: 0, width: 240, height: 84)
        alert.accessoryView = grid
        alert.addButton(withTitle: "Resize")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = wField
        alert.beginSheetModal(for: window!) { [weak self] resp in
            _ = sync
            guard resp == .alertFirstButtonReturn, let self else { return }
            let w = max(1, wField.integerValue), h = max(1, hField.integerValue)
            guard w != curW || h != curH else { return }
            self.resizeTo(pixelWidth: Int(CGFloat(w) * s), pixelHeight: Int(CGFloat(h) * s))
        }
    }

    private func resizeTo(pixelWidth w: Int, pixelHeight h: Int) {
        var flat = state
        flat.background = BackgroundSettings()
        guard let img = renderer.export(flat),
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: img.colorSpace ?? CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { NSSound.beep(); return }
        ctx.interpolationQuality = .high
        ctx.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let out = ctx.makeImage() else { return }
        pushUndo()
        let bg = state.background
        state = EditorState(base: out, canvas: CGRect(x: 0, y: 0, width: w, height: h), background: bg)
        canvas.selection = nil
    }

    // MARK: Closing

    func closeDiscarding() { window?.close() }

    private func closeAfterExport() {
        window?.close()
    }

    func windowWillClose(_ notification: Notification) {
        AnnotateWindowController.open.removeAll { $0 === self }
        AppPolicy.windowClosed()
    }
}

extension Annotation.Kind {
    var isFreehandKind: Bool { self == .pencil || self == .highlighter }
}

extension NSColor {
    func isClose(to other: NSColor) -> Bool {
        guard let a = usingColorSpace(.sRGB), let b = other.usingColorSpace(.sRGB) else { return false }
        return abs(a.redComponent - b.redComponent) < 0.01 && abs(a.greenComponent - b.greenComponent) < 0.01 && abs(a.blueComponent - b.blueComponent) < 0.01
    }
}

/// In-app clipboard for annotation objects (⌘C / ⌘V between editors).
final class AnnotationClipboard {
    static let shared = AnnotationClipboard()
    static let type = NSPasteboard.PasteboardType("app.shotter.annotation")
    var items: [Annotation] = []
}

/// The editor window routes ⌘-shortcuts the menu doesn't cover.
final class EditorWindow: NSWindow {
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let c = windowController as? AnnotateWindowController else { return super.performKeyEquivalent(with: event) }
        let f = event.modifierFlags.intersection([.command, .shift, .option, .control])
        let k = event.charactersIgnoringModifiers?.lowercased() ?? ""
        if c.canvas.isEditingText { return super.performKeyEquivalent(with: event) }
        switch (f, k) {
        case ([.command, .shift], "c"): c.copyImageAndClose(nil); return true
        case ([.command], "c"): c.copy(nil); return true
        case ([.command], "v"): c.paste(nil); return true
        case ([.command], "d"): c.duplicate(nil); return true
        case ([.command], "z"): c.undo(nil); return true
        case ([.command, .shift], "z"): c.redo(nil); return true
        case ([.command], "s"): c.saveDocumentAs(nil); return true
        case ([.command, .option], "s"): c.quickSave(nil); return true
        case ([.command, .shift], "s"): c.saveDocumentAs(nil); return true
        case ([.command], "p"): c.pinImage(nil); return true
        case ([.command], "r"): c.rotateRight(nil); return true
        case ([.command, .shift], "r"): c.rotateLeft(nil); return true
        case ([.command], "i"): c.addImageFromFile(nil); return true
        case ([.command, .shift], "i"): c.addNewScreenshot(nil); return true
        case ([.command, .shift], "t"): c.copyText(nil); return true
        case ([.command], "w"): close(); return true
        case ([.command], "="), ([.command], "+"), ([.command, .shift], "="), ([.command, .shift], "+"): c.zoomIn(nil); return true
        case ([.command], "-"): c.zoomOut(nil); return true
        case ([.command], "0"): c.zoomToFit(nil); return true
        case ([.command], "1"): c.zoomToActualSize(nil); return true
        default: return super.performKeyEquivalent(with: event)
        }
    }
}

/// Round color swatch in the editor toolbar.
final class SwatchButton: NSButton {
    let color: NSColor
    /// Set for favorites: right-click offers to remove it.
    var onRemove: (() -> Void)?

    override func rightMouseDown(with event: NSEvent) {
        guard let onRemove else { return super.rightMouseDown(with: event) }
        let m = NSMenu()
        m.addItem(ClosureMenuItem(title: "Remove from Favorites", action: onRemove))
        NSMenu.popUpContextMenu(m, with: event, for: self)
    }
    private let handler: () -> Void
    var isSelected = false { didSet { needsDisplay = true } }

    init(color: NSColor, action: @escaping () -> Void) {
        self.color = color
        handler = action
        super.init(frame: NSRect(x: 0, y: 0, width: 22, height: 22))
        isBordered = false
        title = ""
        target = self
        self.action = #selector(run)
        widthAnchor.constraint(equalToConstant: 22).isActive = true
        heightAnchor.constraint(equalToConstant: 22).isActive = true
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 3, dy: 3)
        color.setFill()
        NSBezierPath(ovalIn: r).fill()
        NSColor.white.withAlphaComponent(0.35).setStroke()
        let ring = NSBezierPath(ovalIn: r)
        ring.lineWidth = 1
        ring.stroke()
        if isSelected {
            NSColor.white.setStroke()
            let sel = NSBezierPath(ovalIn: bounds.insetBy(dx: 0.75, dy: 0.75))
            sel.lineWidth = 1.5
            sel.stroke()
        }
    }
}

/// "Drag me": drag the finished image into any app.
final class DragHandleView: NSView, NSDraggingSource {
    private let provider: () -> URL?
    var onDragEnded: ((Bool) -> Void)?

    init(provider: @escaping () -> URL?) {
        self.provider = provider
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        toolTip = "Drag the image into any app"
        setAccessibilityLabel("Drag me")
        let icon = NSImageView(image: NSImage(systemSymbolName: "hand.draw", accessibilityDescription: nil)!)
        icon.contentTintColor = .secondaryLabelColor
        let label = NSTextField(labelWithString: "Drag me")
        label.font = .systemFont(ofSize: 12, weight: .medium)
        let stack = NSStackView(views: [icon, label])
        stack.spacing = 5
        stack.edgeInsets = NSEdgeInsets(top: 4, left: 8, bottom: 4, right: 10)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor), stack.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }
    required init?(coder: NSCoder) { fatalError() }

    override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }

    override func mouseDragged(with event: NSEvent) {
        guard let url = provider() else { return }
        let item = NSDraggingItem(pasteboardWriter: url as NSURL)
        let img = NSImage(contentsOf: url) ?? NSImage()
        let w: CGFloat = 140, h = w * img.size.height / max(1, img.size.width)
        let p = convert(event.locationInWindow, from: nil)
        item.setDraggingFrame(NSRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), contents: img)
        beginDraggingSession(with: [item], event: event, source: self)
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) {
        onDragEnded?(operation != [])
    }
}

/// Keeps width and height in proportion while typing in the resize sheet.
final class ResizeFieldSync: NSObject, NSTextFieldDelegate {
    let w: NSTextField, h: NSTextField, keep: NSButton, ratio: Double
    init(w: NSTextField, h: NSTextField, keep: NSButton, ratio: Double) { self.w = w; self.h = h; self.keep = keep; self.ratio = ratio }
    func controlTextDidChange(_ note: Notification) {
        guard keep.state == .on, let f = note.object as? NSTextField else { return }
        if f === w { h.integerValue = Int((Double(w.integerValue) / ratio).rounded()) }
        else { w.integerValue = Int((Double(h.integerValue) * ratio).rounded()) }
    }
}
