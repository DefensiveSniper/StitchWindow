import AppKit
import StitchWindowCore

/// 子进程的程序入口，只显示一个窗口。设置、快捷键、更新和菜单栏图标都由主进程负责。
@MainActor
final class WindowDelegate: NSObject, NSApplicationDelegate {
    private var window: StitchWindow?
    private var watchers: [Any] = []
    private let parent = NSRunningApplication(processIdentifier: getppid())

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.mainMenu = MainMenu.make(app: [
            ActionItem("新建窗口", key: "n") { [weak self] in self?.report(.open) },
            ActionItem("关闭这个窗口", key: "w") { [weak self] in self?.report(.close) },
            ActionItem("设置…", key: ",") { [weak self] in self?.report(.showSettings) }
        ], quit: ActionItem("退出 StitchWindow", key: "q") { NSApp.terminate(nil) })
        watchers.append(NSApp.observe(\.effectiveAppearance) { [weak self] _, _ in
            DispatchQueue.main.async { self?.window?.reload() }
        })
        watchers += [SIGINT, SIGTERM].map(AppDelegate.quit(on:))
        // 主进程退出或关闭这个窗口时管道关闭，走正常退出，恢复被隐藏的应用。
        FileHandle.standardInput.listen({ [weak self] in self?.receive($0) }, onEnd: { NSApp.terminate(nil) })
    }

    private func receive(_ command: WindowCommand) {
        if case .start(let entry, _, _, _, _) = command, window == nil {
            let settings = AppSettings(theme: .system)
            settings.updates.onInstall = { [weak self] in self?.report(.installUpdate) }
            window = StitchWindow(settings: settings, entry: entry) { [weak self] in self?.report($0) }
        }
        window?.perform(command, relayed: true)
    }

    private func report(_ report: WindowReport) {
        // 设置窗口在主进程，先把前台让给它。
        if case .showSettings = report, #available(macOS 14.0, *), let parent { NSApp.yieldActivation(to: parent) }
        guard let data = try? WindowLink.encode(report) else { return }
        try? FileHandle.standardOutput.write(contentsOf: data)
    }

    func applicationDidBecomeActive(_ notification: Notification) { window?.controller.becameActive() }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        window?.controller.showMain()
        return false
    }

    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? {
        let menu = NSMenu()
        window?.dockItems().forEach(menu.addItem)
        return menu
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) { window?.controller.screensChanged() }
    func applicationWillTerminate(_ notification: Notification) { window?.controller.shutdown() }
}

@MainActor
enum MainMenu {
    /// 没有编辑菜单时，文本框无法使用复制、粘贴等快捷键。
    static func make(app items: [NSMenuItem], quit: NSMenuItem) -> NSMenu {
        let app = NSMenu()
        items.forEach(app.addItem)
        app.addItem(.separator())
        app.addItem(quit)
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
