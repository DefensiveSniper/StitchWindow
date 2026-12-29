import CoreGraphics
import Foundation

public enum Theme: String, Codable, CaseIterable, Sendable {
    case system, light, dark
}

/// 需要在重启后保留的内容。
public struct Preferences: Equatable, Sendable {
    public var theme = Theme.system
    /// 已加入的应用，按侧栏顺序排列。
    public var hostedApps: [HostedAppEntry] = []
    /// 所有已加入应用共用的窗口尺寸，不含侧栏和外框。
    public var sharedWindowSize: CGSize?
    /// 同台的排列，退出同台后保留。
    public var focus: FocusLayout?
    public var shortcuts = ShortcutTable.standard
    public var checksForUpdates = true
    public var sharesUsage = true
    /// 当天的匿名上报。
    public var usagePing: UsagePing?

    public init() {}
}

extension Preferences: Codable {
    private enum Key: String, CodingKey {
        case theme, shortcuts, focus
        case hostedApps = "hosted_apps"
        case sharedWindowSize = "shared_window_size"
        case checksForUpdates = "checks_for_updates"
        case sharesUsage = "shares_usage"
        case usagePing = "usage_ping"
    }

    /// 单个字段缺失或无效时只有它回到默认值，不影响其他字段。
    public init(from decoder: Decoder) throws {
        self.init()
        let fields = try decoder.container(keyedBy: Key.self)
        if let value = try? fields.decode(Theme.self, forKey: .theme) { theme = value }
        if let value = try? fields.decode([HostedAppEntry].self, forKey: .hostedApps) { hostedApps = value }
        if let value = try? fields.decode(CGSize.self, forKey: .sharedWindowSize), value.width > 0, value.height > 0 {
            sharedWindowSize = value
        }
        if let value = try? fields.decode(ShortcutTable.self, forKey: .shortcuts) { shortcuts = value }
        if let value = try? fields.decode(Bool.self, forKey: .checksForUpdates) { checksForUpdates = value }
        if let value = try? fields.decode(Bool.self, forKey: .sharesUsage) { sharesUsage = value }
        focus = try? fields.decode(FocusLayout.self, forKey: .focus)
        usagePing = try? fields.decode(UsagePing.self, forKey: .usagePing)
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(theme, forKey: .theme)
        try fields.encode(hostedApps, forKey: .hostedApps)
        try fields.encodeIfPresent(sharedWindowSize, forKey: .sharedWindowSize)
        try fields.encodeIfPresent(focus, forKey: .focus)
        if !checksForUpdates { try fields.encode(false, forKey: .checksForUpdates) }
        if !sharesUsage { try fields.encode(false, forKey: .sharesUsage) }
        try fields.encodeIfPresent(usagePing, forKey: .usagePing)
        if shortcuts != .standard { try fields.encode(shortcuts, forKey: .shortcuts) }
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
