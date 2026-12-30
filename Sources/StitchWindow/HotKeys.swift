import AppKit
import Carbon.HIToolbox
import StitchWindowCore

/// 登记全局快捷键。
///
/// 使用系统的快捷键登记接口：只在按下登记过的组合时收到通知，看不到其他按键，也不需要额外权限。
@MainActor
final class HotKeys {
    private static let signature: OSType = 0x5354_4348 // "STCH"

    private let onPress: (ShortcutAction) -> Void
    /// 登记编号就是在这里的序号。
    private var actions: [(action: ShortcutAction, shortcut: Shortcut?)] = []
    private var registered: [EventHotKeyRef] = []
    /// 临时接收的按键，编号是这个数加上键码。
    private static let captureBase = 1000
    private var captured: [Int: () -> Void] = [:]
    private var captures: [EventHotKeyRef] = []
    private weak var captureOwner: AnyObject?

    /// 面板打开期间由本应用接收这些按键。面板不取得键盘焦点，用这个方式操作才不会影响正在使用的应用。
    ///
    /// 新的面板会接替旧的。`keys` 为空时归还，只对当前的持有者有效。
    func capture(_ keys: [Int: () -> Void]?, for owner: AnyObject) {
        if keys == nil, captureOwner !== owner { return }
        captures.forEach { UnregisterEventHotKey($0) }
        captures = []
        captured = keys ?? [:]
        captureOwner = keys == nil ? nil : owner
        for code in captured.keys {
            var reference: EventHotKeyRef?
            RegisterEventHotKey(
                UInt32(code), 0, EventHotKeyID(signature: Self.signature, id: UInt32(Self.captureBase + code)),
                GetApplicationEventTarget(), 0, &reference
            )
            if let reference { captures.append(reference) }
        }
    }

    /// 系统的回调一直持有本对象的地址，因此它应与应用同寿命。
    init(onPress: @escaping (ShortcutAction) -> Void) {
        self.onPress = onPress
        var pressed = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, context in
            var key = EventHotKeyID()
            let status = GetEventParameter(
                event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID),
                nil, MemoryLayout<EventHotKeyID>.size, nil, &key
            )
            guard status == noErr, key.signature == HotKeys.signature, let context else { return OSStatus(eventNotHandledErr) }
            let number = Int(key.id)
            MainActor.assumeIsolated {
                let keys = Unmanaged<HotKeys>.fromOpaque(context).takeUnretainedValue()
                if number >= HotKeys.captureBase { keys.captured[number - HotKeys.captureBase]?() }
                else if keys.actions.indices.contains(number) { keys.onPress(keys.actions[number].action) }
            }
            return noErr
        }, 1, &pressed, Unmanaged.passUnretained(self).toOpaque(), nil)
    }

    func apply(_ actions: [(action: ShortcutAction, shortcut: Shortcut?)]) {
        self.actions = actions
        resume()
    }

    /// 录制新快捷键时暂停，否则按下已有的组合会直接触发切换。
    func suspend() {
        registered.forEach { UnregisterEventHotKey($0) }
        registered = []
    }

    func resume() {
        suspend()
        for (number, item) in actions.enumerated() {
            if let shortcut = item.shortcut { registered += Self.register(shortcut, number: number) ?? [] }
        }
    }

    /// 系统或其他登记是否已占用这个组合。
    static func isAvailable(_ shortcut: Shortcut) -> Bool {
        guard !systemShortcuts().contains(shortcut), let trial = register(shortcut, number: 0) else { return false }
        trial.forEach { UnregisterEventHotKey($0) }
        return true
    }

    private static func register(_ shortcut: Shortcut, number: Int) -> [EventHotKeyRef]? {
        var references: [EventHotKeyRef] = []
        for code in shortcut.keyCodes {
            var reference: EventHotKeyRef?
            let status = RegisterEventHotKey(
                UInt32(code), shortcut.modifiers.carbon, EventHotKeyID(signature: signature, id: UInt32(number)),
                GetApplicationEventTarget(), 0, &reference
            )
            guard status == noErr, let reference else {
                references.forEach { UnregisterEventHotKey($0) }
                return nil
            }
            references.append(reference)
        }
        return references
    }

    /// 「系统设置 → 键盘快捷键」里已启用的组合。
    private static func systemShortcuts() -> Set<Shortcut> {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let entries = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return Set(entries.compactMap { entry in
            guard entry[kHISymbolicHotKeyEnabled as String] as? Bool == true,
                  let code = entry[kHISymbolicHotKeyCode as String] as? Int,
                  let modifiers = entry[kHISymbolicHotKeyModifiers as String] as? Int else { return nil }
            return Shortcut(keyCode: code, modifiers: Shortcut.Modifiers(carbon: UInt32(truncatingIfNeeded: modifiers)))
        })
    }
}

extension Shortcut.Modifiers {
    /// 同一组修饰键在三处的表示，按 macOS 习惯的显示顺序排列。
    private static let all: [(Self, carbon: Int, flag: NSEvent.ModifierFlags, symbol: String)] = [
        (.control, controlKey, .control, "⌃"), (.option, optionKey, .option, "⌥"),
        (.shift, shiftKey, .shift, "⇧"), (.command, cmdKey, .command, "⌘")
    ]

    init(carbon: UInt32) { self.init(Self.all.filter { carbon & UInt32($0.carbon) != 0 }.map(\.0)) }
    init(_ flags: NSEvent.ModifierFlags) { self.init(Self.all.filter { flags.contains($0.flag) }.map(\.0)) }

    var carbon: UInt32 { Self.all.filter { contains($0.0) }.reduce(0) { $0 | UInt32($1.carbon) } }
    var symbols: String { Self.all.filter { contains($0.0) }.map(\.symbol).joined(separator: " ") }
}

extension Shortcut {
    var title: String { [modifiers.symbols, keyName].filter { !$0.isEmpty }.joined(separator: " ") }

    private static let namedKeys = [
        kVK_Return: "↩", kVK_ANSI_KeypadEnter: "⌤", kVK_Tab: "⇥", kVK_Space: "空格", kVK_Delete: "⌫", kVK_ForwardDelete: "⌦",
        kVK_Escape: "⎋", kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7",
        kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14",
        kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"
    ]

    /// 按当前键盘布局显示字母和符号。
    private var keyName: String {
        if let name = Self.namedKeys[keyCode] { return name }
        let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource().takeRetainedValue()
        guard let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var deadKeys: UInt32 = 0
        var characters = [UniChar](repeating: 0, count: 4)
        var length = 0
        data.withUnsafeBytes { bytes in
            guard let layout = bytes.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return }
            UCKeyTranslate(
                layout, UInt16(keyCode), UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()),
                OptionBits(kUCKeyTranslateNoDeadKeysMask), &deadKeys, characters.count, &length, &characters
            )
        }
        let name = String(utf16CodeUnits: characters, count: length).trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "?" : name.uppercased()
    }
}
