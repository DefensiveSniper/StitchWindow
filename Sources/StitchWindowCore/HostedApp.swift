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

/// 应用的一扇窗口。标题只用于显示，不写入配置。
public struct HostedWindow: Identifiable, Equatable, Sendable {
    /// 系统窗口编号。
    public let id: Int
    public let title: String

    public init(id: Int, title: String) {
        self.id = id
        self.title = title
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
    /// 可以切换的窗口。系统按前后顺序给出，每次切换都会变，这里按编号从早到晚排列。
    public var windows: [HostedWindow] = [] {
        didSet { windows.sort { $0.id < $1.id } }
    }
    /// 正在使用的窗口。
    public var currentWindow: Int?

    public var id: String { entry.bundleID }

    public init(entry: HostedAppEntry, name: String, pid: Int32? = nil) {
        self.entry = entry
        self.name = name
        self.pid = pid
    }

    /// 再次点击时轮换到的窗口，只有一扇时没有。
    public var nextWindow: Int? {
        guard windows.count > 1 else { return nil }
        let next = windows.firstIndex { $0.id == currentWindow }.map { ($0 + 1) % windows.count } ?? 0
        return windows[next].id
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

/// 循环切换经过的一站。`window` 为空时沿用应用当前的窗口。
public struct CycleStop: Equatable, Sendable {
    public let app: String
    public let window: Int?

    public init(app: String, window: Int? = nil) {
        self.app = app
        self.window = window
    }
}

public extension Array where Element == HostedApp {
    /// 从 `current` 出发沿侧栏走到的下一站，到头后从另一端继续。没有别的可去时为空。
    ///
    /// 跳过 `canShow` 为否的应用。`throughWindows` 时依次经过每个应用的每一扇窗口。
    func stop(after current: CycleStop, forward: Bool, throughWindows: Bool, canShow: (HostedApp) -> Bool) -> CycleStop? {
        // 当前应用即使已经不能显示，也要留着它的位置作为起点。
        let stops = filter { $0.id == current.app || canShow($0) }.flatMap { app in
            throughWindows && app.windows.count > 1 ? app.windows.map { CycleStop(app: app.id, window: $0.id) } : [CycleStop(app: app.id)]
        }
        let window = current.window ?? first { $0.id == current.app }?.currentWindow
        guard let from = stops.firstIndex(where: { $0.app == current.app && ($0.window == nil || $0.window == window) })
                ?? stops.firstIndex(where: { $0.app == current.app }) else { return forward ? stops.first : stops.last }
        guard stops.count > 1 else { return nil }
        return stops[(from + (forward ? 1 : stops.count - 1)) % stops.count]
    }

    /// 把应用移到移除自身后的第 `index` 位，越界时取两端。
    mutating func move(id: String, to index: Int) {
        guard let from = firstIndex(where: { $0.id == id }) else { return }
        let app = remove(at: from)
        insert(app, at: Swift.min(Swift.max(index, 0), count))
    }
}
