// EscapeKey.swift (v21): Escape as a global key, only while there is something to cancel. A Carbon hot key
// (RegisterEventHotKey): it needs no macOS permission, it takes the bare Escape from whatever app is in front while it is
// registered, and the moment it is unregistered Escape goes to the other apps again, untouched. ⌘⌥Esc and every other
// combination are never taken. In Space Bar Mode the keyboard tap (SpaceMode.filter) sits before it and handles Esc itself.
import AppKit
import Carbon

final class EscapeKey {
    static let shared = EscapeKey()
    var onPress: (() -> Void)?
    private var ref: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private(set) var lastStatus: OSStatus = noErr
    var armed: Bool { ref != nil }

    /// main thread
    func set(_ on: Bool) {
        if on == armed { return }
        if on { register() } else if let r = ref { UnregisterEventHotKey(r); ref = nil; NSLog("[Escape] released") }
    }

    private func register() {
        if handler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, ref in
                let me = Unmanaged<EscapeKey>.fromOpaque(ref!).takeUnretainedValue()
                DispatchQueue.main.async { me.onPress?() }
                return noErr
            }, 1, &spec, Unmanaged.passUnretained(self).toOpaque(), &handler)
        }
        var r: EventHotKeyRef?
        let id = EventHotKeyID(signature: OSType(0x544B_4553), id: 1)          // 'TKES'
        lastStatus = RegisterEventHotKey(UInt32(kVK_Escape), 0, id, GetApplicationEventTarget(), 0, &r)
        if lastStatus == noErr { ref = r; NSLog("[Escape] taken: something can be cancelled") }
        else { NSLog("[Escape] could not be registered (%d)", Int(lastStatus)) }
    }
}
