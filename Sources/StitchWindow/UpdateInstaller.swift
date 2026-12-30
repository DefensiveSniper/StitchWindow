import AppKit
import Security
import StitchWindowCore

/// 下载新版本，核对签名后替换正在运行的应用。
enum UpdateInstaller {
    enum Problem: LocalizedError {
        case location, download, archive, signature, version

        var errorDescription: String? {
            switch self {
            case .location: return "没有权限替换应用，请先把 StitchWindow 移到「应用程序」"
            case .download: return "下载失败，请检查网络后重试"
            case .archive: return "安装包已损坏，请重试"
            case .signature: return "新版本的签名不一致，已停止更新"
            case .version: return "安装包的版本不对，已停止更新"
            }
        }
    }

    /// 任何一步失败都不会改动现有的应用。
    static func install(_ release: Release, onProgress: @escaping @Sendable (Double) -> Void) async throws {
        // 用户可能从固定在 Dock 里的窗口图标打开，那是一个指向应用的链接。
        let current = Bundle.main.bundleURL.resolvingSymlinksInPath()
        let files = FileManager.default
        // 从安装包或下载目录直接打开时，系统会把应用放在只读的临时位置运行。
        guard !current.path.contains("/AppTranslocation/"), files.isWritableFile(atPath: current.path),
              files.isWritableFile(atPath: current.deletingLastPathComponent().path),
              let folder = try? files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: current, create: true)
        else { throw Problem.location }
        defer { try? files.removeItem(at: folder) }

        let archive = folder.appendingPathComponent("update.zip")
        do {
            try await Download(to: archive, onProgress: onProgress).run(release.archive)
        } catch {
            throw Problem.download
        }
        let unpacked = folder.appendingPathComponent("unpacked")
        try unpack(archive, to: unpacked)
        let fresh = unpacked.appendingPathComponent("StitchWindow.app")
        try verify(fresh, version: release.version)
        _ = try files.replaceItemAt(current, withItemAt: fresh)
    }

    private static func unpack(_ archive: URL, to folder: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        process.arguments = ["-xk", archive.path, folder.path]
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { throw Problem.archive }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw Problem.archive }
    }

    /// 新版本必须满足当前应用自己的签名要求，也就是标识和证书都相同。
    private static func verify(_ app: URL, version: AppVersion) throws {
        var running: SecCode?
        var current: SecStaticCode?
        var fresh: SecStaticCode?
        var requirement: SecRequirement?
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSCheckNestedCode | kSecCSStrictValidate)
        guard SecCodeCopySelf([], &running) == errSecSuccess, let running,
              SecCodeCopyStaticCode(running, [], &current) == errSecSuccess, let current,
              SecCodeCopyDesignatedRequirement(current, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCreateWithPath(app as CFURL, [], &fresh) == errSecSuccess, let fresh,
              SecStaticCodeCheckValidity(fresh, flags, requirement) == errSecSuccess
        else { throw Problem.signature }
        // 签名有效但版本更旧的安装包也不能装。
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))
        guard let text = info?["CFBundleShortVersionString"] as? String, AppVersion(text) == version else { throw Problem.version }
    }

    /// 正在为重新打开而退出。
    @MainActor private(set) static var isRelaunching = false

    /// 等本进程退出后重新打开应用。同一时间只允许运行一个，不能提前启动。
    @MainActor static func relaunch() {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        // 开发测试用的环境变量要带给新进程，否则它会改用真实配置。
        let overrides = ProcessInfo.processInfo.environment.filter { $0.key.hasPrefix("STITCHWINDOW_") }
        let options = overrides.flatMap { ["--env", "\($0.key)=\($0.value)"] }
        // 开启台前调度时不取得前台，正在使用的应用留在原位等底板合回来。关闭时要由它交接前台。
        let quietly = StageGrouper.enabled ? ["-g"] : []
        process.arguments = [
            "-c", "pid=$1; shift; while kill -0 $pid 2>/dev/null; do sleep 0.03; done; exec /usr/bin/open \"$@\"", "sh",
            String(ProcessInfo.processInfo.processIdentifier)
        ] + quietly + [Bundle.main.bundleURL.resolvingSymlinksInPath().path] + options
        isRelaunching = (try? process.run()) != nil
        NSApp.terminate(nil)
    }
}

/// 带进度的单文件下载。
private final class Download: NSObject, URLSessionDownloadDelegate, @unchecked Sendable {
    private let destination: URL
    private let onProgress: @Sendable (Double) -> Void
    private var continuation: CheckedContinuation<Void, Error>?
    private var moveError: Error?

    init(to destination: URL, onProgress: @escaping @Sendable (Double) -> Void) {
        self.destination = destination
        self.onProgress = onProgress
    }

    func run(_ url: URL) async throws {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 30
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        try await withCheckedThrowingContinuation {
            continuation = $0
            session.downloadTask(with: url).resume()
        }
    }

    func urlSession(
        _ session: URLSession, downloadTask: URLSessionDownloadTask, didWriteData written: Int64,
        totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64
    ) {
        if totalBytesExpectedToWrite > 0 { onProgress(Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)) }
    }

    func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask, didFinishDownloadingTo location: URL) {
        // 临时文件在本方法返回后就会被删除。
        do {
            if let response = downloadTask.response as? HTTPURLResponse, response.statusCode != 200 { throw URLError(.badServerResponse) }
            try FileManager.default.moveItem(at: location, to: destination)
        } catch {
            moveError = error
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error = error ?? moveError { continuation?.resume(throwing: error) } else { continuation?.resume() }
        continuation = nil
    }
}
