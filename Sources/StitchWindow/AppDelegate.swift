import AppKit
import StitchWindowCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var controller = StitchController(file: Self.preferencesFile)
    private lazy var host = HostPanelController(controller: controller, actions: self)
    private lazy var dialogs = DialogPresenter(controller: controller)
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
        NSApp.mainMenu = makeMainMenu()
        controller.delegate = self
        dialogs.onPractice = { [weak self] in self?.replayPractice() }
        watchers.append(NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.stitchDidChange() }
        })
        // Ctrl-C 或 `kill` 也走正常退出，保证恢复被隐藏的窗口。
        watchers += [SIGINT, SIGTERM].map(Self.quit(on:))
        if controller.isFirstRun { introduce() } else { begin() }
    }

    private func begin() {
        statusBar = StatusBarController(controller: controller) { [weak self] in self?.railShowSettings() }
        stitchDidChange()
        controller.start()
        controller.updates.setAutomatic(controller.preferences.checksForUpdates)
        controller.usage.setEnabled(controller.preferences.sharesUsage)
    }

    // MARK: - 开场引导

    /// 首次打开先练习，结束后才开始管理真实窗口。中途退出时，下次重新开始。
    private func introduce() {
        let needsTrust = !AX.isTrusted
        let practice = PracticeController(
            preferences: controller.preferences, isReplay: false,
            ending: (needsTrust ? "打开权限，开始使用" : "开始使用", { [weak self] in
                guard let self, let practice = self.practice else { return }
                self.practice = nil
                self.controller.finishFirstRun()
                // 真实的底板出现在同一个位置，看起来是同一个窗口。
                self.host.startOrigin = practice.panel.frame.origin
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
            preferences: controller.preferences, isReplay: true,
            ending: ("完成", { [weak self] in
                guard let self, let practice = self.practice else { return }
                self.practice = nil
                practice.close()
                self.controller.returnFocus()
            })
        )
        self.practice = practice
        NSApp.activate(ignoringOtherApps: true)
        practice.start()
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        if let practice { return practice.showWindow() }
        // 系统隐藏其他应用时也会激活底板，只有明确的重新打开请求才能恢复窗口。
        controller.reorder()
    }

    func applicationDidResignActive(_ notification: Notification) { practice?.showHint() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if let practice { practice.showWindow() } else if !dialogs.isPresenting { controller.showMain() }
        return false
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        practice?.screensChanged()
        controller.screensChanged()
    }

    func applicationWillTerminate(_ notification: Notification) {
        // 首次练习还没结束时不能写配置，否则下次不再出现。
        guard statusBar != nil else { return }
        controller.shutdown()
    }

    private static func quit(on number: Int32) -> Any {
        signal(number, SIG_IGN)
        let watcher = DispatchSource.makeSignalSource(signal: number, queue: .main)
        watcher.setEventHandler { NSApp.terminate(nil) }
        watcher.activate()
        return watcher
    }

    /// 没有编辑菜单时，文本框无法使用复制、粘贴等快捷键。
    private func makeMainMenu() -> NSMenu {
        let app = NSMenu()
        app.addItem(ActionItem("设置…", key: ",") { [weak self] in self?.railShowSettings() })
        app.addItem(.separator())
        app.addItem(withTitle: "退出 StitchWindow", action: #selector(NSApplication.terminate), keyEquivalent: "q")
        let edit = NSMenu(title: "编辑")
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut), keyEquivalent: "x")
        edit.addItem(withTitle: "拷贝", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll), keyEquivalent: "a")
        let main = NSMenu()
        for submenu in [app, edit] {
            let item = NSMenuItem()
            item.submenu = submenu
            main.addItem(item)
        }
        return main
    }
}

extension AppDelegate: StitchControllerDelegate {
    func stitchDidChange() {
        practice?.update(controller.preferences)
        host.reload()
        dialogs.reload()
    }

    func stitchApplyHost(mode: HostMode, frame: CGRect?, dragging: Bool) {
        host.apply(mode: mode, frame: frame, dragging: dragging)
    }

    func stitchOrderHost(below windowNumber: Int) {
        host.order(below: windowNumber)
    }

    var stitchPanel: NSPanel { host.panel }
    var stitchRail: RailView { host.rail }

    func stitchSetGrouped(_ grouped: Bool) {
        host.setGrouped(grouped)
    }

    func stitchShowNotice(_ text: String) {
        statusBar?.showNotice(text)
    }
}

extension AppDelegate: RailViewDelegate {
    func railShowApps() { host.showAddPanel { [weak self] in self?.dialogs.chooseApp() } }
    func railShowSettings() {
        // 练习时先不打开设置，窗口会叠在一起。
        if practice == nil { dialogs.showSettings() }
    }
    func railShowUpdate() { host.showUpdate() }
}
