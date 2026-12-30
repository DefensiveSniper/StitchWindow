/// 一个全局快捷键：修饰键加一个按键。
public struct Shortcut: Hashable, Sendable {
    public struct Modifiers: OptionSet, Hashable, Codable, Sendable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }

        public static let command = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let control = Modifiers(rawValue: 4)
        public static let shift = Modifiers(rawValue: 8)
    }

    /// 系统的虚拟键码。小键盘的数字一律记成主键盘上的同一个数字。
    public let keyCode: Int
    public let modifiers: Modifiers

    public init(keyCode: Int, modifiers: Modifiers) {
        self.keyCode = Self.keypadDigits.firstIndex(of: keyCode).map { Self.digits[$0] } ?? keyCode
        self.modifiers = modifiers
    }

    /// 按 1 … 9、0 排列的键码。
    static let digits = [18, 19, 20, 21, 23, 22, 26, 28, 25, 29]
    static let keypadDigits = [83, 84, 85, 86, 87, 88, 89, 91, 92, 82]

    /// 应当响应的全部键码：数字同时包含主键盘和小键盘。
    public var keyCodes: [Int] {
        [keyCode] + (Self.digits.firstIndex(of: keyCode).map { [Self.keypadDigits[$0]] } ?? [])
    }

    // MARK: - 能否使用

    public enum Problem: Equatable, Sendable {
        /// 没有修饰键，或只有 ⇧，会影响正常打字。
        case needsModifier
        /// 复制、粘贴、退出等各个应用通用的操作。
        case commonCommand
    }

    private static let functionKeys: Set<Int> = [
        122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90
    ]
    /// A C F H M N O P Q S T V W X Z、逗号、反引号、空格、Tab。
    private static let commonCommandKeys: Set<Int> = [0, 8, 3, 4, 46, 45, 31, 35, 12, 1, 17, 9, 13, 7, 6, 43, 50, 49, 48]

    public var problem: Problem? {
        if modifiers.isDisjoint(with: [.command, .option, .control]) {
            return Self.functionKeys.contains(keyCode) ? nil : .needsModifier
        }
        if modifiers.subtracting(.shift) == .command, Self.commonCommandKeys.contains(keyCode) {
            return .commonCommand
        }
        return nil
    }
}

extension Shortcut: Codable {
    private enum Key: String, CodingKey { case key, modifiers }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        self.init(keyCode: try fields.decode(Int.self, forKey: .key), modifiers: try fields.decode(Modifiers.self, forKey: .modifiers))
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(keyCode, forKey: .key)
        try fields.encode(modifiers, forKey: .modifiers)
    }
}

/// 快捷键要做的事。
public enum ShortcutAction: Hashable, Sendable {
    /// 切换到侧栏中的一个位置，从 0 开始。
    case position(Int)
    /// 沿侧栏向上或向下循环切换。
    case previous, next
}

/// 循环切换的快捷键，`nil` 表示没有设置。
public struct CycleShortcuts: Equatable, Sendable {
    /// ⌘⌥↑ 和 ⌘⌥↓。
    public static let standard = CycleShortcuts(
        previous: Shortcut(keyCode: 126, modifiers: [.command, .option]), next: Shortcut(keyCode: 125, modifiers: [.command, .option])
    )

    public var previous: Shortcut?
    public var next: Shortcut?

    public init(previous: Shortcut?, next: Shortcut?) {
        self.previous = previous
        self.next = next
    }
}

extension CycleShortcuts: Codable {
    private enum Key: String, CodingKey { case previous, next }

    /// 缺少或无效的一项用默认值，明确写成空的表示已清除。
    public init(from decoder: Decoder) throws {
        self = .standard
        let fields = try decoder.container(keyedBy: Key.self)
        func read(_ key: Key, or standard: Shortcut?) -> Shortcut? {
            if (try? fields.decodeNil(forKey: key)) == true { return nil }
            return (try? fields.decode(Shortcut.self, forKey: key)) ?? standard
        }
        previous = read(.previous, or: previous)
        next = read(.next, or: next)
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(previous, forKey: .previous)
        try fields.encode(next, forKey: .next)
    }
}

/// 侧栏前十个位置各自的快捷键。对应的是位置，不是具体应用。
public struct ShortcutTable: Equatable, Sendable {
    public static let count = 10
    /// ⌘⌥1 … ⌘⌥9、⌘⌥0。
    public static let standard = ShortcutTable(slots: Shortcut.digits.map { Shortcut(keyCode: $0, modifiers: [.command, .option]) })

    /// `nil` 表示这个位置没有快捷键。
    public private(set) var slots: [Shortcut?]

    private init(slots: [Shortcut?]) { self.slots = slots }

    public mutating func set(_ shortcut: Shortcut?, at position: Int) {
        slots[position] = shortcut
    }
}

extension ShortcutTable: Codable {
    /// 数量不符时按默认值补齐或截断。
    public init(from decoder: Decoder) throws {
        let saved = try [Shortcut?](from: decoder).prefix(Self.count)
        self.init(slots: Array(saved) + Self.standard.slots[saved.count...])
    }

    public func encode(to encoder: Encoder) throws { try slots.encode(to: encoder) }
}
