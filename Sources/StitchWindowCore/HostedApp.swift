import Foundation

/// 用户加入窗口的一个应用，按侧栏顺序保存在 `StitchWindow.json`。
public struct HostedAppEntry: Codable, Equatable, Sendable {
    public var bundleID: String
    public var path: String

    enum CodingKeys: String, CodingKey {
        case bundleID = "bundle_id"
        case path
    }

    public init(bundleID: String, path: String) {
        self.bundleID = bundleID
        self.path = path
    }
}

/// 侧栏中的一个应用及其当前状态。
public struct HostedApp: Identifiable, Equatable, Sendable {
    public var entry: HostedAppEntry
    public var name: String
    /// 未运行时为 `nil`。
    public var pid: Int32?
    /// Dock 提供的即时角标，随应用状态更新。
    public var badge: String?

    public var id: String { entry.bundleID }

    public init(entry: HostedAppEntry, name: String, pid: Int32? = nil) {
        self.entry = entry
        self.name = name
        self.pid = pid
    }

    /// 保留 Dock 的数字和上限标记，避免把进度等状态文字误标成消息数。
    public static func badgeCount(_ label: String?) -> String? {
        guard let label else { return nil }
        let text = label.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = text.hasSuffix("+") ? text.dropLast() : text[...]
        guard digits.allSatisfy(\.isNumber), digits.contains(where: { $0.wholeNumberValue != 0 }) else { return nil }
        return text
    }
}

public extension Array where Element == HostedApp {
    /// 把应用移到移除自身后的第 `index` 位，越界时取两端。
    mutating func move(id: String, to index: Int) {
        guard let from = firstIndex(where: { $0.id == id }) else { return }
        let app = remove(at: from)
        insert(app, at: Swift.min(Swift.max(index, 0), count))
    }
}
