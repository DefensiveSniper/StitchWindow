import Foundation
import StitchWindowCore

/// 每天匿名上报一次，用来统计使用人数。目前没有启用。
@MainActor
final class UsageReporter {
    /// 接收服务的地址，部署方法见 stats/README.md。为空时不发送任何请求，设置里也不显示开关。
    /// 启用时要同时更新 README 的隐私说明。
    private static let service: URL? = nil

    private let load: () -> UsagePing?
    private let save: (UsagePing?) -> Void
    private var timer: Timer?
    private var isSending = false
    private let version = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)

    /// 使用测试配置时不计入统计。`STITCHWINDOW_STATS` 可以指定测试用的接收地址。
    private static let endpoint: URL? = {
        let environment = ProcessInfo.processInfo.environment
        if let address = environment["STITCHWINDOW_STATS"] { return URL(string: address) }
        return environment["STITCHWINDOW_CONFIG"] == nil ? service : nil
    }()

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpShouldSetCookies = false
        // 默认的请求头带有系统版本和语言，换成固定内容。
        configuration.httpAdditionalHeaders = ["User-Agent": "StitchWindow", "Accept-Language": "*"]
        return URLSession(configuration: configuration)
    }()

    static var isAvailable: Bool { endpoint != nil }

    init(load: @escaping () -> UsagePing?, save: @escaping (UsagePing?) -> Void) {
        self.load = load
        self.save = save
    }

    /// 每小时核对一次当天是否已经上报，失败时也由下一次补上。
    func setEnabled(_ enabled: Bool) {
        timer?.invalidate()
        timer = nil
        guard enabled, Self.isAvailable, version != nil else { return }
        sendIfDue()
        let timer = Timer(timeInterval: 60 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.sendIfDue() }
        }
        timer.tolerance = 5 * 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func sendIfDue() {
        let previous = load()
        var ping = UsagePing.current(after: previous)
        if ping != previous { save(ping) }
        guard !ping.isSent, !isSending, let endpoint = Self.endpoint, let version, let body = try? ping.body(version: version) else { return }
        isSending = true
        var request = URLRequest(url: endpoint.appendingPathComponent("ping"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        Task {
            defer { isSending = false }
            guard let (_, response) = try? await session.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 204, load()?.id == ping.id else { return }
            ping.isSent = true
            save(ping)
        }
    }
}
