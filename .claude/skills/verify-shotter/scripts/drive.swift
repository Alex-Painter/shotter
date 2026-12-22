// Synthesizes real mouse and keyboard input, the way a user drives Shotter.
// Compiled once by launch.sh into $RUN_DIR/bin/drive. Needs Accessibility
// permission for the app running it (Terminal, iTerm, or Claude).
//
// Coordinates are global points with the origin at the top-left of the main
// display (the same space `drive screens` prints).
//
// Steps can be chained with `,`:
//   drive key cmd+shift+4 , sleep 600 , drag 200 200 600 500
//
// Steps:
//   trusted                      exit 0 if this process may send input, 1 if not
//   screens                      print each display's bounds and scale
//   window <owner>               print the frontmost window bounds of an app
//   move X Y | click X Y | doubleclick X Y | rightclick X Y
//   down X Y | to X Y | up X Y   press, drag to, release (for multi-step drags)
//   drag X1 Y1 X2 Y2 [STEPS]     press, move in steps, release
//   key COMBO                    e.g. cmd+shift+4, esc, return, a, shift+left
//   hold KEY | release KEY       key down / key up (e.g. hold space)
//   type TEXT                    type literal text
//   scroll DX DY                 precise scroll (pixels)
//   sleep MS
import AppKit
import ApplicationServices

let keyCodes: [String: CGKeyCode] = [
    "a": 0x00, "s": 0x01, "d": 0x02, "f": 0x03, "h": 0x04, "g": 0x05, "z": 0x06, "x": 0x07, "c": 0x08, "v": 0x09,
    "b": 0x0B, "q": 0x0C, "w": 0x0D, "e": 0x0E, "r": 0x0F, "y": 0x10, "t": 0x11, "1": 0x12, "2": 0x13, "3": 0x14,
    "4": 0x15, "6": 0x16, "5": 0x17, "=": 0x18, "9": 0x19, "7": 0x1A, "-": 0x1B, "8": 0x1C, "0": 0x1D, "]": 0x1E,
    "o": 0x1F, "u": 0x20, "[": 0x21, "i": 0x22, "p": 0x23, "l": 0x25, "j": 0x26, "'": 0x27, "k": 0x28, ";": 0x29,
    "\\": 0x2A, ",": 0x2B, "/": 0x2C, "n": 0x2D, "m": 0x2E, ".": 0x2F, "`": 0x32,
    "return": 0x24, "enter": 0x4C, "tab": 0x30, "space": 0x31, "delete": 0x33, "backspace": 0x33, "esc": 0x35, "escape": 0x35,
    "left": 0x7B, "right": 0x7C, "down": 0x7D, "up": 0x7E, "forwarddelete": 0x75,
    "f1": 0x7A, "f2": 0x78, "f3": 0x63, "f4": 0x76, "f5": 0x60, "f6": 0x61, "f7": 0x62, "f8": 0x64,
]
let modifierNames: [String: CGEventFlags] = [
    "cmd": .maskCommand, "command": .maskCommand, "shift": .maskShift, "opt": .maskAlternate, "option": .maskAlternate,
    "alt": .maskAlternate, "ctrl": .maskControl, "control": .maskControl,
]

func fail(_ msg: String) -> Never { FileHandle.standardError.write((msg + "\n").data(using: .utf8)!); exit(1) }

let src = CGEventSource(stateID: .hidSystemState)
var heldButton = false
var heldFlags: CGEventFlags = []

func post(_ e: CGEvent?) { e?.post(tap: .cghidEventTap); usleep(8_000) }

func mouse(_ type: CGEventType, _ p: CGPoint, button: CGMouseButton = .left, clicks: Int64 = 1) {
    let e = CGEvent(mouseEventSource: src, mouseType: type, mouseCursorPosition: p, mouseButton: button)
    e?.setIntegerValueField(.mouseEventClickState, value: clicks)
    e?.flags = heldFlags
    post(e)
}

func current() -> CGPoint { CGEvent(source: nil)?.location ?? .zero }

/// A macOS permission prompt can take keyboard focus, and Return then presses
/// its Allow button. Only a person may answer one, so no key is sent while a
/// prompt is on screen.
func refuseKeysDuringPrompt() {
    let owners = ["UserNotificationCenter", "universalAccessAuthWarn", "CoreServicesUIAgent", "SecurityAgent", "coreautha"]
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list where owners.contains(w[kCGWindowOwnerName as String] as? String ?? "") && (w[kCGWindowLayer as String] as? Int ?? 0) > 0 {
        fail("drive: a macOS prompt is open, so no key was sent. A person has to answer it first.")
    }
}

func key(_ combo: String) {
    refuseKeysDuringPrompt()
    let parts = combo.lowercased().split(separator: "+").map(String.init)
    var flags: CGEventFlags = []
    var code: CGKeyCode?
    for p in parts {
        if let f = modifierNames[p] { flags.insert(f) } else if let k = keyCodes[p] { code = k } else { fail("unknown key '\(p)'") }
    }
    guard let code else { fail("no key in '\(combo)'") }
    let down = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: true)
    down?.flags = flags.union(heldFlags)
    post(down)
    let up = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: false)
    up?.flags = flags.union(heldFlags)
    post(up)
}

func hold(_ name: String, down: Bool) {
    if down { refuseKeysDuringPrompt() }
    let n = name.lowercased()
    if let f = modifierNames[n] {
        if down { heldFlags.insert(f) } else { heldFlags.remove(f) }
        let e = CGEvent(source: src)
        e?.type = .flagsChanged
        e?.flags = heldFlags
        post(e)
        return
    }
    guard let code = keyCodes[n] else { fail("unknown key '\(name)'") }
    let e = CGEvent(keyboardEventSource: src, virtualKey: code, keyDown: down)
    e?.flags = heldFlags
    post(e)
}

func type(_ text: String) {
    for ch in text.utf16 {
        refuseKeysDuringPrompt()
        var c = ch
        let d = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: true)
        d?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
        post(d)
        let u = CGEvent(keyboardEventSource: src, virtualKey: 0, keyDown: false)
        u?.keyboardSetUnicodeString(stringLength: 1, unicodeString: &c)
        post(u)
    }
}

func screens() {
    for s in NSScreen.screens {
        let id = (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
        let b = CGDisplayBounds(id)
        print("display \(id): x=\(Int(b.minX)) y=\(Int(b.minY)) w=\(Int(b.width)) h=\(Int(b.height)) scale=\(s.backingScaleFactor)\(id == CGMainDisplayID() ? " main" : "")")
    }
}

func window(_ owner: String) {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
    for w in list where (w[kCGWindowOwnerName as String] as? String)?.localizedCaseInsensitiveContains(owner) == true
        && (w[kCGWindowLayer as String] as? Int) == 0 {
        let b = w[kCGWindowBounds as String] as? [String: CGFloat] ?? [:]
        print("x=\(Int(b["X"] ?? 0)) y=\(Int(b["Y"] ?? 0)) w=\(Int(b["Width"] ?? 0)) h=\(Int(b["Height"] ?? 0)) id=\(w[kCGWindowNumber as String] ?? 0)")
        return
    }
    fail("no on-screen window for '\(owner)'")
}

// Parse and run.
var args = Array(CommandLine.arguments.dropFirst())
if args.isEmpty { fail("usage: drive <step> [args] [, <step> ...]") }
let needsInput = args.contains { ["move", "click", "doubleclick", "rightclick", "down", "to", "up", "drag", "key", "hold", "release", "type", "scroll"].contains($0) }
if needsInput && !AXIsProcessTrusted() {
    let opts = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
    _ = AXIsProcessTrustedWithOptions(opts)
    fail("drive: this terminal needs Accessibility permission (System Settings → Privacy & Security → Accessibility). Grant it, then retry.")
}

func num(_ i: inout Int) -> CGFloat {
    guard i < args.count, let v = Double(args[i]) else { fail("expected a number after '\(args[max(0, i - 1)])'") }
    i += 1
    return CGFloat(v)
}

var i = 0
while i < args.count {
    let step = args[i]; i += 1
    switch step {
    case ",": continue
    case "trusted":
        print(AXIsProcessTrusted() ? "yes" : "no")
        exit(AXIsProcessTrusted() ? 0 : 1)
    case "screens": screens()
    case "window": window(args[i]); i += 1
    case "move": let p = CGPoint(x: num(&i), y: num(&i)); mouse(.mouseMoved, p)
    case "click":
        let p = CGPoint(x: num(&i), y: num(&i))
        mouse(.mouseMoved, p); mouse(.leftMouseDown, p); mouse(.leftMouseUp, p)
    case "doubleclick":
        let p = CGPoint(x: num(&i), y: num(&i))
        mouse(.mouseMoved, p)
        mouse(.leftMouseDown, p, clicks: 1); mouse(.leftMouseUp, p, clicks: 1)
        mouse(.leftMouseDown, p, clicks: 2); mouse(.leftMouseUp, p, clicks: 2)
    case "rightclick":
        let p = CGPoint(x: num(&i), y: num(&i))
        mouse(.mouseMoved, p); mouse(.rightMouseDown, p, button: .right); mouse(.rightMouseUp, p, button: .right)
    case "down": let p = CGPoint(x: num(&i), y: num(&i)); mouse(.mouseMoved, p); mouse(.leftMouseDown, p); heldButton = true
    case "to":
        let target = CGPoint(x: num(&i), y: num(&i))
        let start = current()
        let n = 12
        for k in 1...n {
            let t = CGFloat(k) / CGFloat(n)
            mouse(heldButton ? .leftMouseDragged : .mouseMoved, CGPoint(x: start.x + (target.x - start.x) * t, y: start.y + (target.y - start.y) * t))
        }
    case "up": let p = CGPoint(x: num(&i), y: num(&i)); mouse(.leftMouseUp, p); heldButton = false
    case "drag":
        let a = CGPoint(x: num(&i), y: num(&i)), b = CGPoint(x: num(&i), y: num(&i))
        var n = 20
        if i < args.count, let s = Int(args[i]) { n = s; i += 1 }
        mouse(.mouseMoved, a); mouse(.leftMouseDown, a)
        for k in 1...n {
            let t = CGFloat(k) / CGFloat(n)
            mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t))
        }
        mouse(.leftMouseUp, b)
    case "key": key(args[i]); i += 1
    case "hold": hold(args[i], down: true); i += 1
    case "release": hold(args[i], down: false); i += 1
    case "type": type(args[i]); i += 1
    case "scroll":
        let dx = Int32(num(&i)), dy = Int32(num(&i))
        post(CGEvent(scrollWheelEvent2Source: src, units: .pixel, wheelCount: 2, wheel1: dy, wheel2: dx, wheel3: 0))
    case "sleep": usleep(useconds_t(num(&i) * 1000))
    default: fail("unknown step '\(step)'")
    }
}
