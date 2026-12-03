import AppKit
import Carbon.HIToolbox

/// 一个快捷键：一个键加几个修饰键。
struct KeyCombo: Equatable {
    var keyCode: UInt32
    /// 系统登记快捷键时用的修饰键写法（cmdKey / optionKey / controlKey / shiftKey 的组合）。
    var modifiers: UInt32

    /// 默认用 ⌃⌥⌘T：三个修饰键一起按，平时几乎不会和别的应用撞上。
    static let standard = KeyCombo(keyCode: UInt32(kVK_ANSI_T), modifiers: UInt32(controlKey | optionKey | cmdKey))

    init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// 从一次按键里读出组合。只按了修饰键不算。
    init(event: NSEvent) {
        self.init(keyCode: UInt32(event.keyCode), modifiers: KeyCombo.carbonModifiers(event.modifierFlags))
    }

    static func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var value = 0
        if flags.contains(.command) { value |= cmdKey }
        if flags.contains(.option) { value |= optionKey }
        if flags.contains(.control) { value |= controlKey }
        if flags.contains(.shift) { value |= shiftKey }
        return UInt32(value)
    }

    private static let functionKeys: [Int: String] = [
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18",
        kVK_F19: "F19", kVK_F20: "F20",
    ]

    private static let specialKeys: [Int: String] = [
        kVK_Space: "空格", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟", kVK_ANSI_KeypadEnter: "⌤",
    ]

    /// 美式键盘上各个键的写法；读不到当前键盘布局时用它。
    private static let ansiKeys: [Int: String] = [
        kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F",
        kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
        kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R",
        kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
        kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z",
        kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3", kVK_ANSI_4: "4",
        kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        kVK_ANSI_Minus: "-", kVK_ANSI_Equal: "=", kVK_ANSI_LeftBracket: "[", kVK_ANSI_RightBracket: "]",
        kVK_ANSI_Semicolon: ";", kVK_ANSI_Quote: "'", kVK_ANSI_Comma: ",", kVK_ANSI_Period: ".",
        kVK_ANSI_Slash: "/", kVK_ANSI_Backslash: "\\", kVK_ANSI_Grave: "`",
    ]

    /// 这个键在键盘上叫什么。
    static func keyName(_ keyCode: UInt32) -> String {
        let code = Int(keyCode)
        if let name = functionKeys[code] ?? specialKeys[code] { return name }
        if let name = layoutName(keyCode), !name.isEmpty { return name }
        return ansiKeys[code] ?? "键\(code)"
    }

    /// 按当前的键盘布局查这个键打出来的字符。
    private static func layoutName(_ keyCode: UInt32) -> String? {
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(),
              let raw = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var length = 0
        var characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { buffer -> OSStatus in
            guard let layout = buffer.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return OSStatus(paramErr) }
            return UCKeyTranslate(layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                                  OptionBits(kUCKeyTranslateNoDeadKeysBit), &deadKeys, characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return nil }
        let text = String(utf16CodeUnits: characters, count: length).uppercased()
        return text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : text
    }

    /// 修饰键的写法，顺序和系统菜单里一样：⌃⌥⇧⌘。
    var modifierLabel: String {
        var text = ""
        if modifiers & UInt32(controlKey) != 0 { text += "⌃" }
        if modifiers & UInt32(optionKey) != 0 { text += "⌥" }
        if modifiers & UInt32(shiftKey) != 0 { text += "⇧" }
        if modifiers & UInt32(cmdKey) != 0 { text += "⌘" }
        return text
    }

    /// 比如 "⌃⌥⌘T"。
    var label: String { modifierLabel + KeyCombo.keyName(keyCode) }

    /// 要带上 ⌘、⌃、⌥ 里的至少一个（F1–F20 可以单独用），不然平时打字就会触发。
    var isUsable: Bool {
        if KeyCombo.functionKeys[Int(keyCode)] != nil { return true }
        return modifiers & UInt32(cmdKey | optionKey | controlKey) != 0
    }

    // MARK: 存取

    private enum Keys {
        static let keyCode = "hotkey.keyCode"
        static let modifiers = "hotkey.modifiers"
        static let disabled = "hotkey.disabled"
    }

    /// 读出保存的快捷键：没设过就是默认的那个；停用了就是 nil。
    static func load(_ defaults: UserDefaults) -> KeyCombo? {
        if defaults.bool(forKey: Keys.disabled) { return nil }
        guard let code = defaults.object(forKey: Keys.keyCode) as? Int,
              let mods = defaults.object(forKey: Keys.modifiers) as? Int,
              code >= 0, mods >= 0 else { return .standard }
        return KeyCombo(keyCode: UInt32(code), modifiers: UInt32(mods))
    }

    static func save(_ combo: KeyCombo?, to defaults: UserDefaults) {
        if let combo {
            defaults.set(Int(combo.keyCode), forKey: Keys.keyCode)
            defaults.set(Int(combo.modifiers), forKey: Keys.modifiers)
            defaults.set(false, forKey: Keys.disabled)
        } else {
            defaults.set(true, forKey: Keys.disabled)
        }
    }
}

/// 向系统登记一个全局快捷键：在任何应用里按下都会收到。不需要「辅助功能」之类的权限。
final class GlobalHotKey {
    var onPress: () -> Void = {}
    private(set) var combo: KeyCombo?

    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    /// 用来认出是自己登记的快捷键（'FTDO'）。
    private static let signature: OSType = 0x4654_444F

    deinit {
        unregister()
        if let handler { RemoveEventHandler(handler) }
    }

    /// 登记快捷键（会先撤掉之前登记的）。返回是否登记成功。
    @discardableResult
    func register(_ combo: KeyCombo) -> Bool {
        unregister()
        guard installHandler() else { return false }
        var reference: EventHotKeyRef?
        let id = EventHotKeyID(signature: GlobalHotKey.signature, id: 1)
        let status = RegisterEventHotKey(combo.keyCode, combo.modifiers, id, GetEventDispatcherTarget(), 0, &reference)
        guard status == noErr, let reference else { return false }
        hotKey = reference
        self.combo = combo
        return true
    }

    func unregister() {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        combo = nil
    }

    /// 自检用：自己造一个「快捷键被按下」的系统事件发给自己，看整条接收的路通不通。
    /// （系统在真的按键时发来的就是这种事件；这里只是不经过键盘。）
    func sendPressForTest() -> Bool {
        guard hotKey != nil else { return false }
        var event: EventRef?
        guard CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyPressed), 0,
                          EventAttributes(kEventAttributeNone), &event) == noErr, let event else { return false }
        defer { ReleaseEvent(event) }
        var id = EventHotKeyID(signature: GlobalHotKey.signature, id: 1)
        guard SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                MemoryLayout<EventHotKeyID>.size, &id) == noErr else { return false }
        return SendEventToEventTarget(event, GetEventDispatcherTarget()) == noErr
    }

    private func installHandler() -> Bool {
        if handler != nil { return true }
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let callback: EventHandlerUPP = { _, event, userData in
            guard let event, let userData else { return OSStatus(eventNotHandledErr) }
            var id = EventHotKeyID()
            let status = GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                                           nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            guard status == noErr, id.signature == GlobalHotKey.signature else { return OSStatus(eventNotHandledErr) }
            let owner = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
            DispatchQueue.main.async { owner.onPress() }
            return noErr
        }
        let status = InstallEventHandler(GetEventDispatcherTarget(), callback, 1, &spec,
                                         Unmanaged.passUnretained(self).toOpaque(), &handler)
        return status == noErr
    }
}
