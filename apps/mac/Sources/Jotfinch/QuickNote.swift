import AppKit
import Carbon.HIToolbox

struct QuickShortcut: Codable, Equatable {
    // Physical keys avoid dependence on the active input method, including IMEs.
    static let keys: [(String,Int)] = [
        ("A",kVK_ANSI_A),("B",kVK_ANSI_B),("C",kVK_ANSI_C),("D",kVK_ANSI_D),("E",kVK_ANSI_E),
        ("F",kVK_ANSI_F),("G",kVK_ANSI_G),("H",kVK_ANSI_H),("I",kVK_ANSI_I),("J",kVK_ANSI_J),
        ("K",kVK_ANSI_K),("L",kVK_ANSI_L),("M",kVK_ANSI_M),("N",kVK_ANSI_N),("O",kVK_ANSI_O),
        ("P",kVK_ANSI_P),("Q",kVK_ANSI_Q),("R",kVK_ANSI_R),("S",kVK_ANSI_S),("T",kVK_ANSI_T),
        ("U",kVK_ANSI_U),("V",kVK_ANSI_V),("W",kVK_ANSI_W),("X",kVK_ANSI_X),("Y",kVK_ANSI_Y),
        ("Z",kVK_ANSI_Z),("0",kVK_ANSI_0),("1",kVK_ANSI_1),("2",kVK_ANSI_2),("3",kVK_ANSI_3),
        ("4",kVK_ANSI_4),("5",kVK_ANSI_5),("6",kVK_ANSI_6),("7",kVK_ANSI_7),("8",kVK_ANSI_8),("9",kVK_ANSI_9)
    ]
    static let combinations: [(String,Int)] = [
        ("⌃⌥⌘",controlKey | optionKey | cmdKey),("⌃⇧⌘",controlKey | shiftKey | cmdKey),
        ("⌃⌥⇧",controlKey | optionKey | shiftKey),("⌃⌥⇧⌘",controlKey | optionKey | shiftKey | cmdKey),
        ("⌃⌥",controlKey | optionKey),("⌃⌘",controlKey | cmdKey)
    ]
    var enabled = false
    var key = "J"
    var combination = "⌃⌥⌘"
    var name: String { combination + key }

    var registration: (code:UInt32,modifiers:UInt32)? {
        guard enabled, let key = Self.keys.first(where:{ $0.0 == self.key }),
              let mods = Self.combinations.first(where:{ $0.0 == combination }) else { return nil }
        return (UInt32(key.1),UInt32(mods.1))
    }
}

enum ShortcutError: LocalizedError {
    case unavailable
    var errorDescription: String? { "这个快捷键已被占用或不能使用，请换一个组合。" }
}

/// Install one narrowly scoped system hot key. The app never installs an event
/// tap or a global keyboard monitor. Other apps' registrations stay active.
@MainActor
final class QuickHotKey {
    private static let identity: OSType = 0x4A464E43
    private static let preference = "Jotfinch.QuickShortcut"
    private var serial: UInt32 = 0
    private var key: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private(set) var selection = QuickShortcut()
    var isActive: Bool { key != nil }
    var action: (() -> Void)?

    func restore() throws {
        guard let bytes = UserDefaults.standard.data(forKey:Self.preference),
              let saved = try? JSONDecoder().decode(QuickShortcut.self,from:bytes) else { return }
        try apply(saved)
    }

    private func installHandler() throws {
        guard handler == nil else { return }
        var event = EventTypeSpec(eventClass:OSType(kEventClassKeyboard),eventKind:UInt32(kEventHotKeyPressed))
        let result = InstallEventHandler(GetApplicationEventTarget(),{ _,event,context in
            guard let event, let context else { return OSStatus(eventNotHandledErr) }
            var value = EventHotKeyID()
            guard GetEventParameter(event,EventParamName(kEventParamDirectObject),EventParamType(typeEventHotKeyID),
                                    nil,MemoryLayout<EventHotKeyID>.size,nil,&value) == noErr else {
                return OSStatus(eventNotHandledErr)
            }
            return MainActor.assumeIsolated {
                let target = Unmanaged<QuickHotKey>.fromOpaque(context).takeUnretainedValue()
                guard value.signature == QuickHotKey.identity, value.id == target.serial, target.isActive
                else { return OSStatus(eventNotHandledErr) }
                target.action?()
                return noErr
            }
        },1,&event,Unmanaged.passUnretained(self).toOpaque(),&handler)
        if result != noErr { throw ShortcutError.unavailable }
    }

    func save(_ shortcut: QuickShortcut) throws {
        let data = try JSONEncoder().encode(shortcut)
        try apply(shortcut)
        UserDefaults.standard.set(data,forKey:Self.preference)
    }

    private func apply(_ shortcut: QuickShortcut) throws {
        if !shortcut.enabled { stop(); selection = shortcut; return }
        guard let next = shortcut.registration else { throw ShortcutError.unavailable }
        if isActive && shortcut == selection { return }
        var list: Unmanaged<CFArray>?
        if CopySymbolicHotKeys(&list) == noErr, let list = list?.takeRetainedValue() as? [[String:Any]] {
            for item in list where item[kHISymbolicHotKeyEnabled as String] as? Bool == true {
                if item[kHISymbolicHotKeyCode as String] as? UInt32 == next.code,
                   item[kHISymbolicHotKeyModifiers as String] as? UInt32 == next.modifiers {
                    throw ShortcutError.unavailable
                }
            }
        }
        try installHandler()
        let candidate = EventHotKeyID(signature:Self.identity,id:serial &+ 1)
        var registered: EventHotKeyRef?
        let result = RegisterEventHotKey(next.code,next.modifiers,candidate,GetApplicationEventTarget(),
                                         OptionBits(kEventHotKeyNoOptions),&registered)
        guard result == noErr, let registered else {
            if key == nil { stop() }
            throw ShortcutError.unavailable
        }
        if let key { UnregisterEventHotKey(key) }
        key = registered
        serial = candidate.id
        selection = shortcut
    }

    func stop() {
        if let key { UnregisterEventHotKey(key); self.key = nil }
        if let handler { RemoveEventHandler(handler); self.handler = nil }
    }
}

final class QuickPanel: NSPanel {
    override func cancelOperation(_ sender: Any?) { close() }
}
