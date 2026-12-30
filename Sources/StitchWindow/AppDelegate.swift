import AppKit
import StitchWindowCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var settings = AppSettings(file: Self.preferencesFile)
    private lazy var windows = StitchWindows(settings: settings)
    private lazy var dialogs = DialogPresenter(windows: windows)
    private var statusBar: StatusBarController?
    /// 开场引导进行期间不为空。
    private var practice: PracticeController?
    /// 需要一直保留的监听：系统外观与终止信号。
    private var watchers: [Any] = []

    /// `STITCHWINDOW_CONFIG` 供开发测试使用，避免改写真实配置。
    private static var preferencesFile: PreferencesFile {
        let override = ProcessInfo.processInfo.environment["STITCHWINDOW_CONFIG"].map { URL(fileURLWithPath: $0) }
        return PreferencesFile(url: override ?? .applicationSupportDirectory.appending(path: "StitchWindow/StitchWindow.json"))
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = MainMenu.make(app: [
            ActionItem("新建窗口", key: "n") { [weak self] in self?.openWindow() },
            ActionItem("设置…", key: ",") { [weak self] in self?.showSettings() }
        ])
        windows.onChange = { [weak self] in self?.reload() }
        windows.showSettings = { [weak self] in self?.showSettings() }
        settings.onChange = { [weak self] in
            self?.windows.refresh()
            self?.reload()
        }
        settings.onNotice = { [weak self] in self?.statusBar?.showNotice($0) }
        dialogs.onPractice = { [weak self] in self?.replayPractice() }
        watchers.append(NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.reload() }
        })
        // Ctrl-C 或 `kill` 也走正常退出，保证恢复被隐藏的窗口。
        watchers += [SIGINT, SIGTERM].map(Self.quit(on:))
        if settings.isFirstRun { introduce() } else { begin() }
    }

    private func begin() {
        statusBar = StatusBarController(windows: windows)
        reload()
        windows.start()
        settings.start()
    }

    // MARK: - 开场引导

    /// 首次打开先练习，结束后才开始管理真实窗口。中途退出时，下次重新开始。
    private func introduce() {
        let needsTrust = !AX.isTrusted
        let practice = PracticeController(
            preferences: settings.preferences, isReplay: false,
            ending: (needsTrust ? "打开权限，开始使用" : "开始使用", { [weak self] in
                guard let self, let practice = self.practice else { return }
                self.practice = nil
                self.settings.finishFirstRun()
                // 真实的底板出现在同一个位置，看起来是同一个窗口。
                self.windows.local.host.startOrigin = practice.panel.frame.origin
                self.begin()
                practice.close()
                if needsTrust { AX.openTrustSettings() }
            })
        )
        self.practice = practice
        NSApp.activate(ignoringOtherApps: true)
        practice.start()
    }

    private func replayPractice() {
        guard practice == nil else { return }
        dialogs.close(returningFocus: false)
        let practice = PracticeController(
            preferences: settings.preferences, isReplay: true,
            ending: ("完成", { [weak self] in
                guard let self, let practice = self.practice else { return }
                self.practice = nil
                practice.close()
                self.windows.local.controller.returnFocus()
            })
        )
        self.practice = practice
        NSApp.activate(ignoringOtherApps: true)
        practice.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if let practice { return practice.showWindow() }
        // 系统隐藏其他应用时也会激活底板，只有明确的重新打开请求才能恢复窗口。
        windows.local.controller.reorder()
    }

    func applicationDidResignActive(_ notification: Notification) { practice?.showHint() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let practice { practice.showWindow() } else if !dialogs.isPresenting { windows.local.controller.showMain() }
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        guard statusBar != nil, practice == nil else { return nil }
        let menu = NSMenu()
        windows.menuItems().forEach(menu.addItem)
        return menu
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        practice?.screensChanged()
        windows.local.controller.screensChanged()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 首次练习还没结束时不能写配置，否则下次不再出现。
        guard statusBar != nil else { return }
        windows.shutdown()
    }

    static func quit(on number: Int32) -> Any {
        signal(number, SIG_IGN)
        let watcher = DispatchSource.makeSignalSource(signal: number, queue: .main)
        watcher.setEventHandler { NSApp.terminate(nil) }
        watcher.activate()
        return watcher
    }

    private func reload() {
        practice?.update(settings.preferences)
        windows.local.reload()
        dialogs.reload()
    }

    private func showSettings() {
        // 练习时先不打开设置，窗口会叠在一起。
        if practice == nil { dialogs.showSettings() }
    }

    private func openWindow() {
        // 开场引导结束前还没有开始管理真实窗口。
        if statusBar != nil, practice == nil { windows.open() }
    }
}
