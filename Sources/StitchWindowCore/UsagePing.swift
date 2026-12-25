import Foundation

/// 匿名使用统计每天上报的内容。标识每天重新生成，不同日期之间无法对应到同一个人。
public struct UsagePing: Codable, Equatable, Sendable {
    /// 世界时日期，与接收端的分日方式一致。
    public let day: String
    public let id: String
    public var isSent = false

    /// 同一天内沿用 `previous`，重启应用或重试都不会重复计数。
    public static func current(after previous: UsagePing?, now: Date = Date()) -> UsagePing {
        let day = Self.day(now)
        if let previous, previous.day == day { return previous }
        return UsagePing(day: day, id: UUID().uuidString.lowercased())
    }

    private static func day(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = .withFullDate
        return formatter.string(from: date)
    }

    /// 除了这两项，不发送任何内容。
    public func body(version: AppVersion) throws -> Data {
        try JSONEncoder().encode(["id": id, "version": version.description])
    }
}
