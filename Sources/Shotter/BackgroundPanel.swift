import AppKit

/// Sidebar in the editor for the background ("beautify") tool.
final class BackgroundPanel: NSView {
    unowned let editor: AnnotateWindowController
    private var fillButtons: [(BackgroundSettings.Fill, FillSwatch)] = []
    private var padding: NSSlider!
    private var radius: NSSlider!
    private var shadowSlider: NSSlider!
    private var aspect: NSPopUpButton!

    init(editor: AnnotateWindowController) {
        self.editor = editor
        super.init(frame: .zero)
        wantsLayer = true
        layer?.backgroundColor = NSColor(white: 0.17, alpha: 1).cgColor
        build()
    }
    required init?(coder: NSCoder) { fatalError() }

    private func build() {
        let stack = NSStackView()
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 10
        stack.edgeInsets = NSEdgeInsets(top: 14, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: leadingAnchor), stack.trailingAnchor.constraint(equalTo: trailingAnchor),
            stack.topAnchor.constraint(equalTo: topAnchor),
        ])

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
        if !row.isEmpty { grid.addRow(with: row + Array(repeating: NSGridCell.emptyContentView, count: 5 - row.count)) }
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
        for v in [padding!, radius!, shadowSlider!, aspect!] as [NSView] { v.widthAnchor.constraint(equalToConstant: 220).isActive = true }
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
