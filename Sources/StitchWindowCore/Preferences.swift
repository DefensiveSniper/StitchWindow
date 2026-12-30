import CoreGraphics
import Foundation

public enum Theme: String, Codable, CaseIterable, Sendable {
    case system, light, dark
}

/// 一个 StitchWindow 窗口里的应用，按侧栏顺序排列，以及它们共用的窗口尺寸（不含侧栏和外框）和名称。
public struct WindowEntry: Equatable, Sendable {
    public var hostedApps: [HostedAppEntry]
    public var sharedWindowSize: CGSize?
    /// 用户起的名称，为空时按里面的应用称呼。
    public private(set) var name: String?

    public init(hostedApps: [HostedAppEntry] = [], sharedWindowSize: CGSize? = nil, name: String? = nil) {
        self.hostedApps = hostedApps
        self.sharedWindowSize = sharedWindowSize
        self.name = name.flatMap(Self.tidied)
    }

    /// Dock 图标的名称，没有起名时为空。它会用作文件名，要去掉路径里不能用的字符。
    public var dockName: String? {
        guard let name else { return nil }
        // 文件名里的冒号显示成斜杠，斜杠不能出现在文件名里。
        let safe = name.replacingOccurrences(of: ":", with: "：").replacingOccurrences(of: "/", with: ":")
        var file = "StitchWindow-" + String(safe.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) || $0 == "\u{200D}" })
        // 文件名最长 255 字节，一个表情可能占二十多个字节。
        while file.utf8.count > 240 { file.removeLast() }
        return file
    }

    /// 名称只占一行，太长的部分在菜单里也显示不下。只有空白时等于没有名称。
    private static func tidied(_ name: String) -> String? {
        let words = name.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }
        let line = words.joined(separator: " ").prefix(40)
        return line.isEmpty ? nil : String(line)
    }
}

/// 需要在重启后保留的内容。
public struct Preferences: Equatable, Sendable {
    public var theme = Theme.system
    /// 所有窗口，至少有一个。一个应用只出现在一个窗口里。
    public var windows = [WindowEntry()]
    public var shortcuts = ShortcutTable.standard
    public var cycleShortcuts = CycleShortcuts.standard
    /// 循环切换时依次经过应用的每一扇窗口，否则每个应用只停一次。
    public var cyclesWindows = false
    public var checksForUpdates = true
    public var sharesUsage = true
    /// 当天的匿名上报。
    public var usagePing: UsagePing?

    public init() {}

    /// 全部快捷键，侧栏位置在前。
    public var shortcutActions: [(action: ShortcutAction, shortcut: Shortcut?)] {
        shortcuts.slots.enumerated().map { (.position($0.offset), $0.element) }
            + [(.previous, cycleShortcuts.previous), (.next, cycleShortcuts.next)]
    }

    public mutating func set(_ shortcut: Shortcut?, for action: ShortcutAction) {
        switch action {
        case .position(let position): shortcuts.set(shortcut, at: position)
        case .previous: cycleShortcuts.previous = shortcut
        case .next: cycleShortcuts.next = shortcut
        }
    }

    /// 已经使用 `shortcut` 的其他操作。
    public func action(using shortcut: Shortcut, except action: ShortcutAction) -> ShortcutAction? {
        shortcutActions.first { $0.action != action && $0.shortcut == shortcut }?.action
    }
}

extension Preferences: Codable {
    private enum Key: String, CodingKey {
        case theme, shortcuts
        case moreWindows = "more_windows"
        case cycleShortcuts = "cycle_shortcuts"
        case cyclesWindows = "cycles_windows"
        case checksForUpdates = "checks_for_updates"
        case sharesUsage = "shares_usage"
        case usagePing = "usage_ping"
    }

    /// 单个字段缺失或无效时只有它回到默认值，不影响其他字段。
    public init(from decoder: Decoder) throws {
        self.init()
        let fields = try decoder.container(keyedBy: Key.self)
        if let value = try? fields.decode(Theme.self, forKey: .theme) { theme = value }
        // 第一个窗口沿用只有一个窗口时的键名，旧版本仍能读取。
        let first = try WindowEntry(from: decoder)
        let others = (try? fields.decode([WindowEntry].self, forKey: .moreWindows)) ?? []
        // 隐藏和前台都以整个应用为单位，同一个应用出现在两个窗口里会互相争抢。
        var known = Set<String>()
        let used = ([first] + others).map { window in
            var window = window
            window.hostedApps.removeAll { !known.insert($0.bundleID).inserted }
            return window
        }.filter { !$0.hostedApps.isEmpty }
        // 空窗口不用恢复，全都是空的时候留一个显示欢迎页。
        windows = used.isEmpty ? [first] : used
        if let value = try? fields.decode(ShortcutTable.self, forKey: .shortcuts) { shortcuts = value }
        if let value = try? fields.decode(CycleShortcuts.self, forKey: .cycleShortcuts) { cycleShortcuts = value }
        if let value = try? fields.decode(Bool.self, forKey: .cyclesWindows) { cyclesWindows = value }
        if let value = try? fields.decode(Bool.self, forKey: .checksForUpdates) { checksForUpdates = value }
        if let value = try? fields.decode(Bool.self, forKey: .sharesUsage) { sharesUsage = value }
        usagePing = try? fields.decode(UsagePing.self, forKey: .usagePing)
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(theme, forKey: .theme)
        try (windows.first ?? WindowEntry()).encode(to: encoder)
        if windows.count > 1 { try fields.encode(Array(windows.dropFirst()), forKey: .moreWindows) }
        if !checksForUpdates { try fields.encode(false, forKey: .checksForUpdates) }
        if !sharesUsage { try fields.encode(false, forKey: .sharesUsage) }
        try fields.encodeIfPresent(usagePing, forKey: .usagePing)
        if shortcuts != .standard { try fields.encode(shortcuts, forKey: .shortcuts) }
        if cycleShortcuts != .standard { try fields.encode(cycleShortcuts, forKey: .cycleShortcuts) }
        if cyclesWindows { try fields.encode(true, forKey: .cyclesWindows) }
    }
}

extension WindowEntry: Codable {
    private enum Key: String, CodingKey {
        case hostedApps = "hosted_apps"
        case sharedWindowSize = "shared_window_size"
        case name = "window_name"
    }

    public init(from decoder: Decoder) throws {
        self.init()
        let fields = try decoder.container(keyedBy: Key.self)
        if let value = try? fields.decode([HostedAppEntry].self, forKey: .hostedApps) { hostedApps = value }
        if let value = try? fields.decode(CGSize.self, forKey: .sharedWindowSize), value.width > 0, value.height > 0 {
            sharedWindowSize = value
        }
        name = (try? fields.decode(String.self, forKey: .name)).flatMap(Self.tidied)
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(hostedApps, forKey: .hostedApps)
        try fields.encodeIfPresent(sharedWindowSize, forKey: .sharedWindowSize)
        try fields.encodeIfPresent(name, forKey: .name)
    }
}

/// 保存偏好设置的 JSON 文件。
public struct PreferencesFile: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

    public var exists: Bool { FileManager.default.fileExists(atPath: url.path) }

    /// 文件不存在时返回默认值。文件损坏时先改名备份，避免随后的写入覆盖用户数据。
    public func read() -> Preferences {
        guard let data = try? Data(contentsOf: url) else { return Preferences() }
        do {
            return try JSONDecoder().decode(Preferences.self, from: data)
        } catch {
            let backup = url.appendingPathExtension("broken")
            try? FileManager.default.removeItem(at: backup)
            try? FileManager.default.moveItem(at: url, to: backup)
            return Preferences()
        }
    }

    public func write(_ preferences: Preferences) throws {
        let folder = url.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(preferences).write(to: url, options: .atomic)
    }
}
