import AppKit
import Carbon.HIToolbox

/// A key with its modifiers. `fn` is a modifier here, like on the keyboard.
struct Shortcut: Codable, Equatable, Hashable {
    var keyCode: UInt16
    var fn: Bool
    var control: Bool
    var option: Bool
    var shift: Bool
    var command: Bool

    /// fn + the key left of 1 (or of Z on ISO keyboards): one left hand.
    static let defaultNext = Shortcut(
        keyCode: UInt16(kVK_ANSI_Grave), fn: true, control: false, option: false, shift: false, command: false)
    static let defaultRedo = Shortcut(
        keyCode: UInt16(kVK_ANSI_Grave), fn: true, control: false, option: false, shift: true, command: false)
    /// fn + the key above: Tab, next to the record key.
    static let defaultMicrophone = Shortcut(
        keyCode: UInt16(kVK_Tab), fn: true, control: false, option: false, shift: false, command: false)

    init(keyCode: UInt16, fn: Bool, control: Bool, option: Bool, shift: Bool, command: Bool) {
        self.keyCode = keyCode
        self.fn = fn
        self.control = control
        self.option = option
        self.shift = shift
        self.command = command
    }

    init(event: NSEvent) {
        let flags = event.modifierFlags
        self.init(
            keyCode: event.keyCode, fn: flags.contains(.function) && !Shortcut.fnKeys.contains(event.keyCode),
            control: flags.contains(.control), option: flags.contains(.option),
            shift: flags.contains(.shift), command: flags.contains(.command))
    }

    /// Keys whose events always carry the fn flag (arrows, F keys, ...).
    static let fnKeys: Set<UInt16> = [
        UInt16(kVK_LeftArrow), UInt16(kVK_RightArrow), UInt16(kVK_UpArrow), UInt16(kVK_DownArrow),
        UInt16(kVK_Home), UInt16(kVK_End), UInt16(kVK_PageUp), UInt16(kVK_PageDown),
        UInt16(kVK_ForwardDelete), UInt16(kVK_Help),
        UInt16(kVK_F1), UInt16(kVK_F2), UInt16(kVK_F3), UInt16(kVK_F4), UInt16(kVK_F5), UInt16(kVK_F6),
        UInt16(kVK_F7), UInt16(kVK_F8), UInt16(kVK_F9), UInt16(kVK_F10), UInt16(kVK_F11), UInt16(kVK_F12),
    ]

    var carbonModifiers: UInt32 {
        var value: UInt32 = 0
        if fn { value |= UInt32(kEventKeyModifierFnMask) }
        if control { value |= UInt32(controlKey) }
        if option { value |= UInt32(optionKey) }
        if shift { value |= UInt32(shiftKey) }
        if command { value |= UInt32(cmdKey) }
        return value
    }

    /// The parts of the shortcut, for keycaps: `fn`, `⇧`, `` ` ``.
    var symbols: [String] {
        var parts: [String] = []
        if fn { parts.append("fn") }
        if control { parts.append("⌃") }
        if option { parts.append("⌥") }
        if shift { parts.append("⇧") }
        if command { parts.append("⌘") }
        parts.append(Shortcut.keyName(keyCode))
        return parts
    }

    var display: String { symbols.joined(separator: " ") }

    static func keyName(_ code: UInt16) -> String {
        let named: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Escape: "esc", kVK_Delete: "⌫",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        ]
        if let name = named[Int(code)] { return name }
        return translatedKey(code) ?? "#\(code)"
    }

    /// The character of a key in the current keyboard layout.
    private static func translatedKey(_ code: UInt16) -> String? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue(),
              let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData)
        else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var chars = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return -1 }
            return UCKeyTranslate(
                layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, chars.count, &length, &chars)
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: chars, count: length).trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text.uppercased()
    }
}

enum HotkeyAction: Sendable { case next, redo, microphone }

/// Global shortcuts, as Carbon hot keys: macOS takes the keys from the other
/// apps and gives them to this one. They need no permission, also with `fn`.
/// Do not use an event tap: it needs access to all data of the person.
@MainActor
final class HotkeyCenter {
    static let shared = HotkeyCenter()

    var handler: ((HotkeyAction) -> Void)?

    private var hotkeys: [EventHotKeyRef] = []
    private var eventHandler: EventHandlerRef?
    private var actions: [HotkeyAction] = []
    private var paused = false

    /// Install the shortcuts of the settings again.
    func reload() {
        hotkeys.forEach { UnregisterEventHotKey($0) }
        hotkeys = []
        actions = []
        guard !paused else { return }
        if eventHandler == nil {
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), hotkeyCallback, 1, &spec, nil, &eventHandler)
        }
        let shortcuts: [(Shortcut, HotkeyAction)] = [
            (Settings.nextShortcut, .next), (Settings.redoShortcut, .redo), (Settings.microphoneShortcut, .microphone),
        ]
        for (index, (shortcut, action)) in shortcuts.enumerated() {
            actions.append(action)
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x5354_5243), id: UInt32(index))
            RegisterEventHotKey(
                UInt32(shortcut.keyCode), shortcut.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref)
            if let ref { hotkeys.append(ref) }
        }
    }

    /// While the user records a new shortcut, its field must get all keys.
    func setPaused(_ value: Bool) {
        guard paused != value else { return }
        paused = value
        reload()
    }

    fileprivate func fired(index: Int) {
        guard actions.indices.contains(index) else { return }
        handler?(actions[index])
    }
}

private func hotkeyCallback(
    _: EventHandlerCallRef?, event: EventRef?, _: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
        MemoryLayout<EventHotKeyID>.size, nil, &id)
    let index = Int(id.id)
    MainActor.assumeIsolated { HotkeyCenter.shared.fired(index: index) }
    return noErr
}
