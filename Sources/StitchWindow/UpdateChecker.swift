import AppKit
import StitchWindowCore

/// 查询 GitHub 上最新的正式版本，并在用户确认后安装。
@MainActor
final class UpdateChecker {
    enum State: Equatable {
        case idle, checking, latest, failed
        case available(Release)
        case installing(Release, percent: Int)
    }

    private static let interval: TimeInterval = 24 * 60 * 60

    private(set) var state = State.idle { didSet { if state != oldValue { onChange() } } }
    var available: Release? {
        switch state {
        case .available(let release), .installing(let release, _): return release
        default: return nil
        }
    }
    /// 上次更新失败的原因。
    private(set) var problem: String?
    /// 侧栏需要显示的内容。
    var pending: PendingUpdate? {
        switch state {
        case .available(let release): return PendingUpdate(release: release, problem: problem)
        case .installing(let release, let percent): return PendingUpdate(release: release, percent: percent)
        default: return nil
        }
    }
    /// 其他窗口的进程自己不检查也不安装，跟着主进程显示，点更新时交给它。
    var onInstall: (() -> Void)?

    func follow(_ pending: PendingUpdate?) {
        problem = pending?.problem
        state = pending.map { update in
            update.percent.map { .installing(update.release, percent: $0) } ?? .available(update.release)
        } ?? .idle
    }
    private let onChange: () -> Void
    private var timer: Timer?
    private var lastCheck = Date.distantPast
    /// 用 swift run 直接运行时没有版本号，不检查。
    private let current = (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init)

    /// `STITCHWINDOW_UPDATES` 指向本地目录，供开发测试使用。签名照样核对。
    private let source = ProcessInfo.processInfo.environment["STITCHWINDOW_UPDATES"]
        .map { UpdateSource(folder: URL(fileURLWithPath: $0)) } ?? .github

    private let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.httpShouldSetCookies = false
        return URLSession(configuration: configuration)
    }()

    init(onChange: @escaping () -> Void) {
        self.onChange = onChange
    }

    /// 开启时马上检查一次，之后每天一次。每小时核对是否到期，睡眠后也不会错过。
    func setAutomatic(_ enabled: Bool) {
        timer?.invalidate()
        timer = nil
        guard enabled else { return }
        checkIfDue()
        let timer = Timer(timeInterval: 60 * 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkIfDue() }
        }
        timer.tolerance = 5 * 60
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func checkIfDue() {
        if Date().timeIntervalSince(lastCheck) >= Self.interval { check(isAutomatic: true) }
    }

    /// 自动检查失败时不打扰用户，保留原来的结果，一小时后再试。
    func check(isAutomatic: Bool = false) {
        guard let current, state != .checking else { return }
        if case .installing = state { return }
        let previous = state
        if !isAutomatic { state = .checking }
        Task {
            do {
                var request = URLRequest(url: source.latest)
                request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
                let (data, response) = try await session.data(for: request)
                if let response = response as? HTTPURLResponse, response.statusCode != 200 { throw URLError(.badServerResponse) }
                let release = try Release(data: data, source: source)
                lastCheck = Date()
                if case .installing = state { return }
                state = release.version > current ? .available(release) : .latest
            } catch {
                if !isAutomatic { state = .failed } else if state == .checking { state = previous }
            }
        }
    }

    /// 下载并替换应用，成功后重新打开。
    func install() {
        guard case .available(let release) = state else { return }
        if let onInstall { return onInstall() }
        problem = nil
        state = .installing(release, percent: 0)
        Task {
            do {
                try await UpdateInstaller.install(release) { progress in
                    // 每 5% 刷新一次，避免频繁重画。
                    let percent = Int(progress * 20) * 5
                    Task { @MainActor in
                        guard case .installing(_, let shown) = self.state, percent > shown else { return }
                        self.state = .installing(release, percent: percent)
                    }
                }
                UpdateInstaller.relaunch()
            } catch {
                problem = (error as? UpdateInstaller.Problem)?.errorDescription ?? "更新失败：\(error.localizedDescription)"
                state = .available(release)
            }
        }
    }
}
