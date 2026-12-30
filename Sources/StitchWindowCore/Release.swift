import Foundation

/// 形如 1.2.3 的版本号，可以带前缀 v。末尾缺少的部分按 0 处理。
public struct AppVersion: Comparable, Codable, Sendable, CustomStringConvertible {
    private let parts: [Int]

    public init?(_ text: String) {
        let digits = text.hasPrefix("v") ? text.dropFirst() : text[...]
        var parts: [Int] = []
        for part in digits.split(separator: ".", omittingEmptySubsequences: false) {
            guard part.allSatisfy(\.isASCII), let number = Int(part), number >= 0 else { return nil }
            parts.append(number)
        }
        while parts.count > 1, parts.last == 0 { parts.removeLast() }
        self.parts = parts
    }

    public static func < (one: Self, other: Self) -> Bool { one.parts.lexicographicallyPrecedes(other.parts) }

    public var description: String {
        (parts + Array(repeating: 0, count: max(0, 3 - parts.count))).map(String.init).joined(separator: ".")
    }
}

/// GitHub 上的一个正式版本。
public struct Release: Equatable, Codable, Sendable {
    public let version: AppVersion
    /// 安装包。由版本标签拼出，不使用返回内容里的地址。
    public let archive: URL
    /// 发布说明里的前几条要点，已去掉 Markdown 标记。
    public let highlights: [String]

    public init(data: Data, source: UpdateSource = .github) throws {
        struct Body: Decodable {
            let tag_name: String
            let body: String?
        }
        let content = try JSONDecoder().decode(Body.self, from: data)
        let tag = content.tag_name
        guard let version = AppVersion(tag) else {
            throw DecodingError.dataCorrupted(.init(codingPath: [], debugDescription: "无法识别的版本 \(tag)"))
        }
        self.version = version
        archive = source.downloads.appendingPathComponent(tag).appendingPathComponent("StitchWindow.zip")
        highlights = Self.highlights(in: content.body ?? "")
    }

    private static func highlights(in notes: String) -> [String] {
        let items = notes.split(whereSeparator: \.isNewline).filter { $0.hasPrefix("- ") || $0.hasPrefix("* ") }
        return items.prefix(4).map { item in
            let text = String(item.dropFirst(2))
                .replacingOccurrences(of: #"\[([^\]]*)\]\([^)]*\)"#, with: "$1", options: .regularExpression)
                .replacingOccurrences(of: #"\*\*|`"#, with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            return text.hasSuffix("。") ? String(text.dropLast()) : text
        }
    }
}

/// 可以安装的新版本，以及安装的进展。
public struct PendingUpdate: Equatable, Codable, Sendable {
    public var release: Release
    /// 正在下载时的进度，还没有开始时为空。
    public var percent: Int?
    /// 上次更新失败的原因。
    public var problem: String?

    public init(release: Release, percent: Int? = nil, problem: String? = nil) {
        self.release = release
        self.percent = percent
        self.problem = problem
    }
}

/// 版本信息和安装包的来源。
public struct UpdateSource: Sendable {
    public let latest: URL
    public let downloads: URL

    public static let github = UpdateSource(
        latest: URL(string: "https://api.github.com/repos/DefensiveSniper/StitchWindow/releases/latest")!,
        downloads: URL(string: "https://github.com/DefensiveSniper/StitchWindow/releases/download")!
    )

    /// 开发测试用的本地目录，里面是 latest 文件和按标签分开的安装包。
    public init(folder: URL) {
        self.init(latest: folder.appendingPathComponent("latest"), downloads: folder)
    }

    private init(latest: URL, downloads: URL) {
        self.latest = latest
        self.downloads = downloads
    }
}
