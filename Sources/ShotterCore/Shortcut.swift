import Foundation

/// A keyboard shortcut stored as a virtual key code plus Carbon modifier flags.
public struct Shortcut: Codable, Equatable, Hashable {
    public var keyCode: UInt32
    public var modifiers: UInt32   // Carbon: cmdKey, shiftKey, optionKey, controlKey

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    // Carbon modifier bits (from HIToolbox/Events.h), duplicated so this
    // target needs no Carbon import.
    public static let cmd: UInt32 = 1 << 8
    public static let shift: UInt32 = 1 << 9
    public static let option: UInt32 = 1 << 11
    public static let control: UInt32 = 1 << 12

    // A few virtual key codes (kVK_ANSI_*).
    public enum Key {
        public static let k2: UInt32 = 0x13, k3: UInt32 = 0x14, k4: UInt32 = 0x15, k5: UInt32 = 0x17
        public static let k6: UInt32 = 0x16, k7: UInt32 = 0x1A, k8: UInt32 = 0x1C, k9: UInt32 = 0x19
    }

    public var displayString: String {
        var s = ""
        if modifiers & Shortcut.control != 0 { s += "⌃" }
        if modifiers & Shortcut.option != 0 { s += "⌥" }
        if modifiers & Shortcut.shift != 0 { s += "⇧" }
        if modifiers & Shortcut.cmd != 0 { s += "⌘" }
        return s + Shortcut.keyName(keyCode)
    }

    public static func keyName(_ code: UInt32) -> String {
        let names: [UInt32: String] = [
            0x00: "A", 0x0B: "B", 0x08: "C", 0x02: "D", 0x0E: "E", 0x03: "F", 0x05: "G", 0x04: "H",
            0x22: "I", 0x26: "J", 0x28: "K", 0x25: "L", 0x2E: "M", 0x2D: "N", 0x1F: "O", 0x23: "P",
            0x0C: "Q", 0x0F: "R", 0x01: "S", 0x11: "T", 0x20: "U", 0x09: "V", 0x0D: "W", 0x07: "X",
            0x10: "Y", 0x06: "Z",
            0x1D: "0", 0x12: "1", 0x13: "2", 0x14: "3", 0x15: "4", 0x17: "5", 0x16: "6", 0x1A: "7",
            0x1C: "8", 0x19: "9",
            0x7A: "F1", 0x78: "F2", 0x63: "F3", 0x76: "F4", 0x60: "F5", 0x61: "F6", 0x62: "F7",
            0x64: "F8", 0x65: "F9", 0x6D: "F10", 0x67: "F11", 0x6F: "F12",
            0x31: "Space", 0x24: "↩", 0x30: "⇥", 0x33: "⌫", 0x35: "⎋",
            0x7B: "←", 0x7C: "→", 0x7D: "↓", 0x7E: "↑",
            0x1B: "-", 0x18: "=", 0x21: "[", 0x1E: "]", 0x29: ";", 0x27: "'", 0x2B: ",", 0x2F: ".",
            0x2C: "/", 0x2A: "\\", 0x32: "`",
        ]
        return names[code] ?? "Key\(code)"
    }

    /// Defaults that take over the macOS screenshot keys, as CleanShot users do.
    public static let defaults: [CaptureCommand: Shortcut] = [
        .captureFullscreen: Shortcut(keyCode: Key.k3, modifiers: cmd | shift),
        .captureArea: Shortcut(keyCode: Key.k4, modifiers: cmd | shift),
        .captureWindow: Shortcut(keyCode: Key.k5, modifiers: cmd | shift),
        .capturePrevious: Shortcut(keyCode: Key.k6, modifiers: cmd | shift),
        .selfTimer: Shortcut(keyCode: Key.k8, modifiers: cmd | shift),
        .captureText: Shortcut(keyCode: Key.k2, modifiers: cmd | shift),
        .scrollingCapture: Shortcut(keyCode: Key.k7, modifiers: cmd | shift),
        .recordArea: Shortcut(keyCode: Key.k9, modifiers: cmd | shift),
    ]
}
