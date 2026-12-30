import CoreGraphics
import Foundation

/// 菜单里列出的一个窗口。
public struct WindowSummary: Codable, Equatable, Sendable {
    public var id: Int
    public var title: String
    public var apps: [String]

    public init(id: Int, title: String, apps: [String]) {
        self.id = id
        self.title = title
        self.apps = apps
    }
}

/// 主进程发给窗口的请求。每个窗口是一个进程，台前调度才会把它们分到不同的组。
public enum WindowCommand: Codable, Equatable, Sendable {
    /// 开始管理应用。`waiting` 时先不出现，`origin` 是应用窗口左上角的位置。
    /// `hidden` 是已经隐藏的应用，第一次用到时再显示。
    /// `parked` 表示开启台前调度时底板先停在左侧缩略图里，不改变前台。没有 `waiting` 时，随后加到台前的应用下面。
    case start(WindowEntry, waiting: Bool, origin: CGPoint?, hidden: [String], parked: Bool)
    /// 外观、其他窗口或新版本有变化。
    case update(theme: Theme, others: [WindowSummary], release: PendingUpdate?)
    case show
    /// 按下快捷键。
    case press(position: Int)
    /// 按下循环切换的快捷键。窗口的进程不读设置，循环方式一并告诉它。
    case cycle(forward: Bool, throughWindows: Bool)
    /// 接收从另一个窗口移来的应用。`opening` 为否时只加进侧栏，不改变前台。
    case receive(path: String, hidden: Bool, opening: Bool)
    /// 悄悄移出这个应用，准备好以后以 `handedOver` 回应。
    case handOver(id: String)
    /// 应用已经被系统放进另一个窗口的分组，直接放手。
    case letGo(id: String)
    /// 换一个进程接着显示这个窗口。收起底板，隐藏的应用保持隐藏，以 `retired` 回应。
    case retire
}

/// 窗口告诉主进程的事情。
public enum WindowReport: Codable, Equatable, Sendable {
    case changed(WindowEntry)
    case focused
    case open
    case close
    /// 移到编号为 `to` 的窗口，为空时新建。
    case move(id: String, to: Int?)
    /// 想加入的应用在另一个窗口里。`dropped` 表示用户已经把它的窗口拖进来。
    case claim(id: String, dropped: Bool)
    /// `hidden` 表示应用由原窗口隐藏着，接手的一方负责恢复显示。
    case handedOver(id: String, path: String, origin: CGPoint?, hidden: Bool)
    /// 已经收起，`hidden` 里的应用由接替的窗口负责恢复显示。
    case retired(hidden: [String])
    /// 用户关掉了窗口里唯一的应用。
    case emptied
    case showSettings
    /// 安装新版本。下载和替换由主进程完成。
    case installUpdate
    /// 只退出这个窗口，分组留着。
    case quit
    case notice(String)
}

/// 在管道里按行传递消息，一行一条。
public enum WindowLink {
    public static func encode<T: Encodable>(_ message: T) throws -> Data {
        // JSON 会转义字符串里的换行，分隔符不会出现在内容中。
        try JSONEncoder().encode(message) + Data([0x0A])
    }

    /// 管道可能把一条消息拆开，或把几条合在一起送达。
    public struct Reader<T: Decodable> {
        private var pending = Data()

        public init() {}

        public mutating func read(_ data: Data) -> [T] {
            pending.append(data)
            var messages: [T] = []
            while let end = pending.firstIndex(of: 0x0A) {
                if let message = try? JSONDecoder().decode(T.self, from: pending[pending.startIndex..<end]) { messages.append(message) }
                pending = Data(pending[(end + 1)...])
            }
            return messages
        }
    }
}
