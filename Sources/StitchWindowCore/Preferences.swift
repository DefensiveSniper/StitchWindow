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
    public var shortcuts = ShortcutTable.standard

    public init() {}
}

extension Preferences: Codable {
    private enum Key: String, CodingKey {
        case theme, shortcuts
        case hostedApps = "hosted_apps"
        case sharedWindowSize = "shared_window_size"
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
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(theme, forKey: .theme)
        try fields.encode(hostedApps, forKey: .hostedApps)
        try fields.encodeIfPresent(sharedWindowSize, forKey: .sharedWindowSize)
        if shortcuts != .standard { try fields.encode(shortcuts, forKey: .shortcuts) }
    }
}

/// 保存偏好设置的 JSON 文件。
public struct PreferencesFile: Sendable {
    public let url: URL

    public init(url: URL) {
        self.url = url
    }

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
