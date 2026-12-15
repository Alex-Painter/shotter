import AppKit
import Carbon.HIToolbox
import ShotterCore

/// Global hotkeys through Carbon's RegisterEventHotKey. This needs no
/// Accessibility permission, which is why most menu bar utilities use it.
final class HotKeyManager {
    static let shared = HotKeyManager()

    private var refs: [EventHotKeyRef] = []
    private var actions: [UInt32: CaptureCommand] = [:]
    private var handlerInstalled = false
    var onCommand: ((CaptureCommand) -> Void)?
    /// Commands whose shortcut could not be registered (usually because
    /// macOS's own screenshot shortcut still owns it).
    private(set) var failed: [CaptureCommand] = []

    private static let signature: OSType = 0x53_48_4F_54 // 'SHOT'

    func registerAll() {
        unregisterAll()
        installHandler()
        failed = []
        var id: UInt32 = 1
        for cmd in CaptureCommand.hotkeyable {
            guard let s = Settings.shared.shortcut(for: cmd) else { continue }
            var ref: EventHotKeyRef?
            let hkID = EventHotKeyID(signature: HotKeyManager.signature, id: id)
            let status = RegisterEventHotKey(s.keyCode, s.modifiers, hkID, GetApplicationEventTarget(), 0, &ref)
            if status == noErr, let ref {
                refs.append(ref)
                actions[id] = cmd
            } else {
                failed.append(cmd)
                NSLog("shotter: could not register hotkey \(s.displayString) for \(cmd.rawValue): \(status)")
            }
            id += 1
        }
    }

    func unregisterAll() {
        refs.forEach { UnregisterEventHotKey($0) }
        refs = []
        actions = [:]
    }

    /// Temporarily disable hotkeys (while recording a new shortcut).
    func suspend() { unregisterAll() }

    private func installHandler() {
        guard !handlerInstalled else { return }
        handlerInstalled = true
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ -> OSStatus in
            var hkID = EventHotKeyID()
            let err = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                        nil, MemoryLayout<EventHotKeyID>.size, nil, &hkID)
            guard err == noErr, hkID.signature == HotKeyManager.signature else { return OSStatus(eventNotHandledErr) }
            let mgr = HotKeyManager.shared
            if let cmd = mgr.actions[hkID.id] {
                DispatchQueue.main.async { mgr.onCommand?(cmd) }
            }
            return noErr
        }, 1, &spec, nil, nil)
    }
}

extension NSEvent.ModifierFlags {
    var carbonFlags: UInt32 {
        var m: UInt32 = 0
        if contains(.command) { m |= Shortcut.cmd }
        if contains(.shift) { m |= Shortcut.shift }
        if contains(.option) { m |= Shortcut.option }
        if contains(.control) { m |= Shortcut.control }
        return m
    }
}
