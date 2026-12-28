import AppKit
import StitchWindowCore

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private lazy var controller = StitchController(file: Self.preferencesFile)
    private lazy var host = HostPanelController(controller: controller, actions: self)
    private lazy var dialogs = DialogPresenter(controller: controller)
    private var statusBar: StatusBarController?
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
        statusBar = StatusBarController(controller: controller) { [weak self] in self?.railShowSettings() }
        stitchDidChange()
        watchers.append(NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.stitchDidChange() }
        })
        // Ctrl-C 或 `kill` 也走正常退出，保证恢复被隐藏的窗口。
        watchers += [SIGINT, SIGTERM].map(Self.quit(on:))
        controller.start()
        controller.updates.setAutomatic(controller.preferences.checksForUpdates)
        controller.usage.setEnabled(controller.preferences.sharesUsage)
    }

    func applicationDidBecomeActive(_ notification: Notification) {
        // 系统隐藏其他应用时也会激活底板，只有明确的重新打开请求才能恢复窗口。
        controller.reorder()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !dialogs.isPresenting { controller.showMain() }
        return false
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        controller.screensChanged()
    }

    func applicationWillTerminate(_ notification: Notification) {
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
    func railShowSettings() { dialogs.showSettings() }
    func railShowUpdate() { host.showUpdate() }
}
