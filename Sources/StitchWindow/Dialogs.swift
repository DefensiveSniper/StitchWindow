import AppKit
import StitchWindowCore
import UniformTypeIdentifiers

/// 设置窗口，以及选择应用的系统窗口。
@MainActor
final class DialogPresenter: NSObject, NSWindowDelegate {
    private let controller: StitchController
    private var window: NSWindow?
    private var settingsView: SettingsView?
    var isPresenting: Bool { window != nil }
    /// 从设置里重看开场引导。
    var onPractice: () -> Void = {}
    private var returnsFocus = true

    init(controller: StitchController) {
        self.controller = controller
    }

    /// 用系统的文件选择窗口挑一个应用，适合没有在运行的应用。
    func chooseApp() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.application]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        NSApp.activate(ignoringOtherApps: true)
        panel.begin { [controller] response in
            if response == .OK, let url = panel.url { controller.add(url) } else { controller.returnFocus() }
        }
    }

    func showSettings() {
        let view = SettingsView(controller: controller, onPractice: onPractice)
        present(view, title: "设置")
        settingsView = view
        reload()
    }

    func reload() {
        window?.appearance = controller.preferences.theme.appearance
        if let settingsView {
            window?.backgroundColor = Palette.current(controller.preferences.theme).backdrop
            settingsView.reload()
        }
    }

    func close(returningFocus: Bool = true) {
        returnsFocus = returningFocus
        window?.close()
        returnsFocus = true
    }

    /// 内容铺满整个窗口，标题栏只留下关闭按钮。
    private func present(_ content: NSView, title: String) {
        if let window {
            window.delegate = nil
            window.close()
        }
        settingsView = nil
        let window = NSWindow(contentRect: .zero, styleMask: [.titled, .closable], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = title
        window.level = .floating
        window.appearance = controller.preferences.theme.appearance
        window.delegate = self
        window.styleMask.insert(.fullSizeContentView)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.titlebarSeparatorStyle = .none
        // 空工具栏会让关闭按钮下移，正好落在分类栏里。
        window.toolbar = NSToolbar()
        window.toolbarStyle = .unified
        window.isMovableByWindowBackground = true
        window.contentView = content
        window.setContentSize(content.fittingSize)
        window.center()
        self.window = window
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    func windowWillClose(_ notification: Notification) {
        window = nil
        settingsView = nil
        if returnsFocus { controller.returnFocus() }
    }
}
