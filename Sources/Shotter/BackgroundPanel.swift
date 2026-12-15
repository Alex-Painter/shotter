import AppKit

/// Sidebar in the editor for the background ("beautify") tool.
final class BackgroundPanel: NSView {
    unowned let editor: AnnotateWindowController
    private var fillButtons: [(BackgroundSettings.Fill, FillSwatch)] = []
    private var padding: NSSlider!
    private var radius: NSSlider!
    private var shadowSlider: NSSlider!
    private var aspect: NSPopUpButton!
    private var alignButtons: [BackgroundSettings.Alignment: NSButton] = [:]
    private var presets: NSPopUpButton!
    private var customColor: NSColorWell!
    private var imageSwatch: FillSwatch?

    init(editor: AnnotateWindowController) {
        self.editor = editor
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.17, alpha: 1).cgColor
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        let scroll = NSScrollView()
        scroll.hasVerticalScroller = true
        scroll.drawsBackground = false
        scroll.translatesAutoresizingMaskIntoConstraints = false
        addSubview(scroll)
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: leadingAnchor), scroll.trailingAnchor.constraint(equalTo: trailingAnchor),
            scroll.topAnchor.constraint(equalTo: topAnchor), scroll.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
        let stack = FlippedStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        scroll.documentView = stack
        stack.widthAnchor.constraint(equalTo: scroll.contentView.widthAnchor).isActive = true

        // Presets
        stack.addArrangedSubview(header("Preset"))
        presets = NSPopUpButton(frame: .zero, pullsDown: true)
        presets.target = self
        presets.action = #selector(presetChosen(_:))
        stack.addArrangedSubview(presets)
        rebuildPresets()

        stack.addArrangedSubview(header("Background"))
        var fills: [BackgroundSettings.Fill] = [.none]
        fills += BackgroundSettings.gradients.indices.map { .gradient($0) }
        fills += BackgroundSettings.solids.map { .solid($0) }
        fills.append(.wallpaper)
        let grid = NSGridView(numberOfColumns: 5, rows: 0)
        grid.rowSpacing = 6
        grid.columnSpacing = 6
        var row: [NSView] = []
        for f in fills {
            let b = FillSwatch(fill: f) { [weak self] in self?.setFill(f) }
            fillButtons.append((f, b))
            row.append(b)
            if row.count == 5 { grid.addRow(with: row); row = [] }
        }
        // Your own color and image.
        customColor = NSColorWell(style: .minimal)
        customColor.toolTip = "Custom color"
        customColor.target = self
        customColor.action = #selector(customColorChosen(_:))
        customColor.widthAnchor.constraint(equalToConstant: 36).isActive = true
        customColor.heightAnchor.constraint(equalToConstant: 30).isActive = true
        let imageButton = NSButton(image: NSImage(systemSymbolName: "photo.badge.plus", accessibilityDescription: "Choose image")!,
                                   target: self, action: #selector(chooseImage))
        imageButton.bezelStyle = .texturedRounded
        imageButton.toolTip = "Use an image as the background"
        imageButton.widthAnchor.constraint(equalToConstant: 36).isActive = true
        row += [customColor, imageButton]
        while !row.isEmpty {
            let chunk = Array(row.prefix(5))
            row.removeFirst(chunk.count)
            grid.addRow(with: chunk + Array(repeating: NSGridCell.emptyContentView, count: 5 - chunk.count))
        }
        stack.addArrangedSubview(grid)

        padding = slider(min: 0, max: 200, action: #selector(paddingChanged))
        radius = slider(min: 0, max: 40, action: #selector(radiusChanged))
        shadowSlider = slider(min: 0, max: 1, action: #selector(shadowChanged))
        stack.addArrangedSubview(header("Padding")); stack.addArrangedSubview(padding)
        stack.addArrangedSubview(header("Corner radius")); stack.addArrangedSubview(radius)
        stack.addArrangedSubview(header("Shadow")); stack.addArrangedSubview(shadowSlider)

        stack.addArrangedSubview(header("Aspect ratio"))
        aspect = NSPopUpButton(frame: .zero, pullsDown: false)
        BackgroundSettings.Aspect.allCases.forEach { aspect.addItem(withTitle: $0 == .auto ? "Auto" : $0.rawValue) }
        aspect.target = self
        aspect.action = #selector(aspectChanged)
        stack.addArrangedSubview(aspect)

        stack.addArrangedSubview(header("Alignment"))
        let alignGrid = NSGridView(numberOfColumns: 3, rows: 0)
        alignGrid.rowSpacing = 4
        alignGrid.columnSpacing = 4
        let all = BackgroundSettings.Alignment.allCases
        for r in 0..<3 {
            alignGrid.addRow(with: (0..<3).map { c -> NSView in
                let a = all[r * 3 + c]
                let b = NSButton(image: NSImage(systemSymbolName: a.symbol, accessibilityDescription: a.rawValue)!, target: self,
                                 action: #selector(alignmentChosen(_:)))
                b.setButtonType(.pushOnPushOff)
                b.bezelStyle = .texturedRounded
                b.identifier = NSUserInterfaceItemIdentifier(a.rawValue)
                b.toolTip = "Align " + a.rawValue
                b.widthAnchor.constraint(equalToConstant: 30).isActive = true
                alignButtons[a] = b
                return b
            })
        }
        alignGrid.widthAnchor.constraint(equalToConstant: 98).isActive = true
        stack.addArrangedSubview(alignGrid)

        let balance = NSButton(title: "Auto Balance", target: self, action: #selector(autoBalance))
        balance.bezelStyle = .rounded
        balance.toolTip = "Even out the empty space around the content, so it sits centered"
        stack.addArrangedSubview(balance)

        for v in [padding!, radius!, shadowSlider!, aspect!, presets!] as [NSView] { v.widthAnchor.constraint(equalToConstant: 220).isActive = true }
        sync()
    }

    private func header(_ s: String) -> NSTextField {
        let t = NSTextField(labelWithString: s)
        t.font = .systemFont(ofSize: 11, weight: .semibold)
        t.textColor = .secondaryLabelColor
        return t
    }

    private func slider(min: Double, max: Double, action: Selector) -> NSSlider {
        let s = NSSlider(value: min, minValue: min, maxValue: max, target: self, action: action)
        s.isContinuous = true
        return s
    }

    func sync() {
        let b = editor.state.background
        for (f, btn) in fillButtons { btn.isSelected = f == b.fill }
        padding?.doubleValue = Double(b.padding)
        radius?.doubleValue = Double(b.cornerRadius)
        shadowSlider?.doubleValue = Double(b.shadow)
        aspect?.selectItem(at: BackgroundSettings.Aspect.allCases.firstIndex(of: b.aspect) ?? 0)
        for (a, btn) in alignButtons {
            btn.state = a == b.alignment ? .on : .off
            btn.contentTintColor = a == b.alignment ? .controlAccentColor : .secondaryLabelColor
        }
    }

    private func change(_ f: (inout BackgroundSettings) -> Void) {
        // A slider drag becomes one undo step: the change stays open
        // until the mouse goes up.
        editor.beginChange()
        var b = editor.state.background
        f(&b)
        editor.state.background = b
        if NSApp.currentEvent?.type != .leftMouseDragged { editor.endChange() }
        sync()
    }

    private func setFill(_ fill: BackgroundSettings.Fill) { change { $0.fill = fill } }
    @objc private func paddingChanged() { change { $0.padding = CGFloat(padding.doubleValue.rounded()) } }
    @objc private func radiusChanged() { change { $0.cornerRadius = CGFloat(radius.doubleValue.rounded()) } }
    @objc private func shadowChanged() { change { $0.shadow = CGFloat(shadowSlider.doubleValue) } }
    @objc private func aspectChanged() { change { $0.aspect = BackgroundSettings.Aspect.allCases[aspect.indexOfSelectedItem] } }
    @objc private func customColorChosen(_ sender: NSColorWell) { change { $0.fill = .solid(sender.color) } }

    @objc private func alignmentChosen(_ sender: NSButton) {
        guard let id = sender.identifier?.rawValue, let a = BackgroundSettings.Alignment(rawValue: id) else { return }
        change { $0.alignment = a }
    }

    @objc private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .OK, let url = panel.url, let src = CGImageSourceCreateWithURL(url as CFURL, nil) else { return }
            let opts: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 4000,
                                         kCGImageSourceCreateThumbnailWithTransform: true]
            guard let img = CGImageSourceCreateThumbnailAtIndex(src, 0, opts as CFDictionary) else { NSSound.beep(); return }
            self?.setFill(.image(img))
        }
    }

    @objc private func autoBalance() { editor.autoBalance() }

    // MARK: Presets

    private func rebuildPresets() {
        presets.removeAllItems()
        presets.addItem(withTitle: "Presets")
        for name in BackgroundPresets.names { presets.addItem(withTitle: name) }
        if !BackgroundPresets.names.isEmpty { presets.menu?.addItem(.separator()) }
        presets.addItem(withTitle: "Save Current as Preset…")
        let del = NSMenuItem(title: "Delete Preset", action: nil, keyEquivalent: "")
        let sub = NSMenu()
        for name in BackgroundPresets.names { sub.addItem(ClosureMenuItem(title: name) { [weak self] in BackgroundPresets.delete(name); self?.rebuildPresets() }) }
        del.submenu = sub
        del.isEnabled = !BackgroundPresets.names.isEmpty
        presets.menu?.addItem(del)
        let def = NSMenuItem(title: "Use for Window Captures", action: nil, keyEquivalent: "")
        let defSub = NSMenu()
        defSub.addItem(ClosureMenuItem(title: "Built-in") { BackgroundPresets.windowPreset = nil })
        for name in BackgroundPresets.names {
            let i = ClosureMenuItem(title: name) { BackgroundPresets.windowPreset = name }
            i.state = BackgroundPresets.windowPreset == name ? .on : .off
            defSub.addItem(i)
        }
        def.submenu = defSub
        presets.menu?.addItem(def)
    }

    @objc private func presetChosen(_ sender: NSPopUpButton) {
        guard let title = sender.selectedItem?.title else { return }
        if title == "Save Current as Preset…" { savePreset(); return }
        guard let b = BackgroundPresets.load(title) else { return }
        change { $0 = b }
    }

    private func savePreset() {
        let alert = NSAlert()
        alert.messageText = "Save Background Preset"
        let field = NSTextField(string: "My background")
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Save")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        alert.beginSheetModal(for: window!) { [weak self] resp in
            guard resp == .alertFirstButtonReturn, let self else { return }
            let name = field.stringValue.trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty else { return }
            BackgroundPresets.save(self.editor.state.background, as: name)
            self.rebuildPresets()
        }
    }
}

/// Background settings saved by name (CleanShot's background presets).
enum BackgroundPresets {
    private static let key = "Editor.BackgroundPresets"
    private static let windowKey = "Editor.WindowBackgroundPreset"

    private static var all: [String: Data] {
        get { UserDefaults.standard.dictionary(forKey: key) as? [String: Data] ?? [:] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    static var names: [String] { all.keys.sorted() }

    static func save(_ b: BackgroundSettings, as name: String) {
        guard let data = try? JSONEncoder().encode(EditorProject.Background(b)) else { return }
        all[name] = data
    }

    static func load(_ name: String) -> BackgroundSettings? {
        guard let data = all[name], let b = try? JSONDecoder().decode(EditorProject.Background.self, from: data) else { return nil }
        return b.settings
    }

    static func delete(_ name: String) {
        all[name] = nil
        if windowPreset == name { windowPreset = nil }
    }

    /// The preset window captures in the "on a background" style use.
    static var windowPreset: String? {
        get { UserDefaults.standard.string(forKey: windowKey) }
        set { UserDefaults.standard.set(newValue, forKey: windowKey) }
    }
}

/// Top-aligned content in a scroll view.
final class FlippedStackView: NSStackView {
    override var isFlipped: Bool { true }
}

final class FillSwatch: NSButton {
    private let fill: BackgroundSettings.Fill
    private let handler: () -> Void
    var isSelected = false { didSet { needsDisplay = true } }

    init(fill: BackgroundSettings.Fill, action: @escaping () -> Void) {
        self.fill = fill
        handler = action
        super.init(frame: NSRect(x: 0, y: 0, width: 36, height: 36))
        isBordered = false
        title = ""
        target = self
        self.action = #selector(run)
        widthAnchor.constraint(equalToConstant: 36).isActive = true
        heightAnchor.constraint(equalToConstant: 36).isActive = true
        switch fill {
        case .none: toolTip = "No background"
        case .gradient(let i): toolTip = BackgroundSettings.gradients[i].0
        case .solid: toolTip = "Solid color"
        case .wallpaper: toolTip = "Desktop wallpaper"
        case .image: toolTip = "Image"
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    @objc private func run() { handler() }

    override func draw(_ dirtyRect: NSRect) {
        let r = bounds.insetBy(dx: 3, dy: 3)
        let path = NSBezierPath(roundedRect: r, xRadius: 6, yRadius: 6)
        switch fill {
        case .none:
            NSColor(white: 0.25, alpha: 1).setFill(); path.fill()
            NSColor.systemRed.setStroke()
            let slash = NSBezierPath(); slash.move(to: CGPoint(x: r.minX + 4, y: r.minY + 4)); slash.line(to: CGPoint(x: r.maxX - 4, y: r.maxY - 4))
            slash.lineWidth = 2; slash.stroke()
        case .gradient(let i):
            let g = BackgroundSettings.gradients[i]
            NSGradient(starting: g.1, ending: g.2)?.draw(in: path, angle: -45)
        case .solid(let c):
            c.setFill(); path.fill()
        case .image(let img):
            NSGraphicsContext.saveGraphicsState()
            path.addClip()
            NSImage(cgImage: img, size: .zero).draw(in: r)
            NSGraphicsContext.restoreGraphicsState()
        case .wallpaper:
            NSColor.systemTeal.setFill(); path.fill()
            if let img = NSImage(systemSymbolName: "photo", accessibilityDescription: nil) {
                img.draw(in: r.insetBy(dx: 7, dy: 8))
            }
        }
        NSColor.white.withAlphaComponent(0.2).setStroke()
        path.lineWidth = 1
        path.stroke()
        if isSelected {
            NSColor.controlAccentColor.setStroke()
            let sel = NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 8, yRadius: 8)
            sel.lineWidth = 2
            sel.stroke()
        }
    }
}
