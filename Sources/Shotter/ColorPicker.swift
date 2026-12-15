import AppKit

/// Pick any color on screen with the system loupe. From the menu bar it
/// copies the hex value; the editor uses it to set the drawing color.
@MainActor
enum ColorPicker {
    private static var sampler: NSColorSampler?

    static func pick(_ done: @escaping (NSColor) -> Void) {
        let s = NSColorSampler()
        sampler = s
        s.show { color in
            MainActor.assumeIsolated {
                sampler = nil
                if let color { done(color) }
            }
        }
    }

    static func pickToClipboard() {
        pick { color in
            let hex = color.hexString
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(hex, forType: .string)
            FavoriteColors.addRecent(color)
            Toast.show("Copied \(hex)", detail: color.rgbDescription)
        }
    }
}

/// Colors the user saved in the editor, shown after the palette.
enum FavoriteColors {
    private static let key = "Editor.FavoriteColors"
    private static let recentKey = "ColorPicker.Recent"
    static let limit = 8

    static var all: [NSColor] {
        (UserDefaults.standard.array(forKey: key) as? [[Double]] ?? []).map(EditorProject.color)
    }

    static func add(_ c: NSColor) {
        var list = all.filter { !$0.isClose(to: c) }
        list.append(c)
        if list.count > limit { list.removeFirst(list.count - limit) }
        save(list)
    }

    static func remove(_ c: NSColor) { save(all.filter { !$0.isClose(to: c) }) }

    private static func save(_ list: [NSColor]) {
        UserDefaults.standard.set(list.map(EditorProject.rgba), forKey: key)
        NotificationCenter.default.post(name: changed, object: nil)
    }

    static let changed = Notification.Name("ShotterFavoriteColorsChanged")

    /// The last few colors picked from the menu bar.
    static func addRecent(_ c: NSColor) {
        var list = (UserDefaults.standard.array(forKey: recentKey) as? [[Double]] ?? []).map(EditorProject.color).filter { !$0.isClose(to: c) }
        list.insert(c, at: 0)
        UserDefaults.standard.set(list.prefix(10).map(EditorProject.rgba), forKey: recentKey)
    }
}

extension NSColor {
    var hexString: String {
        let c = usingColorSpace(.sRGB) ?? .black
        return String(format: "#%02X%02X%02X", Int((c.redComponent * 255).rounded()), Int((c.greenComponent * 255).rounded()),
                      Int((c.blueComponent * 255).rounded()))
    }
    var rgbDescription: String {
        let c = usingColorSpace(.sRGB) ?? .black
        return "rgb(\(Int((c.redComponent * 255).rounded())), \(Int((c.greenComponent * 255).rounded())), \(Int((c.blueComponent * 255).rounded())))"
    }
}
