import AppKit
import ApplicationServices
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

    func matches(_ flags: CGEventFlags, keyCode: UInt16) -> Bool {
        keyCode == self.keyCode
            && flags.contains(.maskSecondaryFn) == fn
            && flags.contains(.maskControl) == control
            && flags.contains(.maskAlternate) == option
            && flags.contains(.maskShift) == shift
            && flags.contains(.maskCommand) == command
    }

    /// Keys whose events always carry the fn flag (arrows, F keys, ...).
    static let fnKeys: Set<UInt16> = [
        UInt16(kVK_LeftArrow), UInt16(kVK_RightArrow), UInt16(kVK_UpArrow), UInt16(kVK_DownArrow),
        UInt16(kVK_Home), UInt16(kVK_End), UInt16(kVK_PageUp), UInt16(kVK_PageDown),
        UInt16(kVK_ForwardDelete), UInt16(kVK_Help),
        UInt16(kVK_F1), UInt16(kVK_F2), UInt16(kVK_F3), UInt16(kVK_F4), UInt16(kVK_F5), UInt16(kVK_F6),
        UInt16(kVK_F7), UInt16(kVK_F8), UInt16(kVK_F9), UInt16(kVK_F10), UInt16(kVK_F11), UInt16(kVK_F12),
    ]

    /// Event taps see fn on these keys without the fn key held.
    var tapFlagsIgnoreFn: Bool { Shortcut.fnKeys.contains(keyCode) }

    var carbonModifiers: UInt32 {
        var value: UInt32 = 0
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

/// Global shortcuts. With Accessibility access, an event tap sees `fn` and
/// takes the key from other apps. Without it, Carbon hot keys work for
/// shortcuts without `fn`.
@MainActor
final class HotkeyCenter {
    static let shared = HotkeyCenter()

    var handler: ((HotkeyAction) -> Void)?
    private(set) var active = false
    /// A shortcut needs Accessibility access that the app does not have.
    private(set) var needsAccessibility = false

    /// The event tap gets the keys. After a new grant, macOS can keep them from
    /// the running app until it opens again.
    var seesKeys: Bool {
        tap != nil && (!Permission.hasAppChoice || CGPreflightListenEventAccess())
    }

    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var carbonRefs: [EventHotKeyRef] = []
    private var carbonHandler: EventHandlerRef?
    fileprivate var shortcuts: [(Shortcut, HotkeyAction)] = []
    private var paused = false

    /// Install the shortcuts of the settings again.
    func reload() {
        uninstall()
        shortcuts = [(Settings.nextShortcut, .next), (Settings.redoShortcut, .redo),
                     (Settings.microphoneShortcut, .microphone)]
        needsAccessibility = false
        if Permission.accessibility.isAllowed, installTap() {
            active = true
            return
        }
        needsAccessibility = shortcuts.contains { $0.0.fn }
        installCarbon()
        active = !carbonRefs.isEmpty
    }

    /// No shortcut fires while the user records a new one.
    func setPaused(_ value: Bool) { paused = value }

    fileprivate func fire(_ action: HotkeyAction) {
        guard !paused else { return }
        handler?(action)
    }

    fileprivate func reenableTap() {
        if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
    }

    fileprivate var isPaused: Bool { paused }

    private func installTap() -> Bool {
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        guard let tap = CGEvent.tapCreate(
            tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
            eventsOfInterest: mask, callback: hotkeyTapCallback, userInfo: nil)
        else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        tapSource = source
        return true
    }

    private func installCarbon() {
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), carbonCallback, 1, &spec, nil, &carbonHandler)
        for (index, entry) in shortcuts.enumerated() where !entry.0.fn {
            var ref: EventHotKeyRef?
            let id = EventHotKeyID(signature: OSType(0x5354_5243), id: UInt32(index))
            if RegisterEventHotKey(
                UInt32(entry.0.keyCode), entry.0.carbonModifiers, id, GetApplicationEventTarget(), 0, &ref) == noErr,
               let ref
            {
                carbonRefs.append(ref)
            }
        }
    }

    private func uninstall() {
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        }
        tap = nil
        tapSource = nil
        carbonRefs.forEach { UnregisterEventHotKey($0) }
        carbonRefs = []
        if let carbonHandler { RemoveEventHandler(carbonHandler) }
        carbonHandler = nil
        active = false
    }

    fileprivate func carbonFired(index: Int) {
        guard shortcuts.indices.contains(index) else { return }
        fire(shortcuts[index].1)
    }
}

/// Runs on the main run loop: the tap source is on the main thread.
private func hotkeyTapCallback(
    proxy: CGEventTapProxy, type: CGEventType, event: CGEvent, userInfo: UnsafeMutableRawPointer?
) -> Unmanaged<CGEvent>? {
    if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
        MainActor.assumeIsolated { HotkeyCenter.shared.reenableTap() }
        return Unmanaged.passUnretained(event)
    }
    guard type == .keyDown else { return Unmanaged.passUnretained(event) }
    let code = UInt16(event.getIntegerValueField(.keyboardEventKeycode))
    let repeated = event.getIntegerValueField(.keyboardEventAutorepeat) != 0
    let flags = event.flags
    let action: HotkeyAction? = MainActor.assumeIsolated {
        let center = HotkeyCenter.shared
        guard !center.isPaused else { return nil }
        return center.shortcuts.first { shortcut, _ in
            var flags = flags
            if shortcut.tapFlagsIgnoreFn, !shortcut.fn { flags.remove(.maskSecondaryFn) }
            return shortcut.matches(flags, keyCode: code)
        }?.1
    }
    guard let action else { return Unmanaged.passUnretained(event) }
    if !repeated {
        MainActor.assumeIsolated { HotkeyCenter.shared.fire(action) }
    }
    return nil
}

private func carbonCallback(
    _: EventHandlerCallRef?, event: EventRef?, _: UnsafeMutableRawPointer?
) -> OSStatus {
    guard let event else { return OSStatus(eventNotHandledErr) }
    var id = EventHotKeyID()
    GetEventParameter(
        event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil,
        MemoryLayout<EventHotKeyID>.size, nil, &id)
    let index = Int(id.id)
    MainActor.assumeIsolated { HotkeyCenter.shared.carbonFired(index: index) }
    return noErr
}
