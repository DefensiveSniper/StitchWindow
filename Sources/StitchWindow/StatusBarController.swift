import AppKit
import StitchWindowCore

@MainActor
final class StatusBarController: NSObject, NSMenuDelegate {
    private let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
    private let controller: StitchController
    private let showSettings: () -> Void
    private var notice: NSPopover?

    init(controller: StitchController, showSettings: @escaping () -> Void) {
        self.controller = controller
        self.showSettings = showSettings
        super.init()
        statusItem.button?.image = Self.icon
        statusItem.button?.toolTip = "StitchWindow"
        let menu = NSMenu()
        menu.delegate = self
        statusItem.menu = menu
    }

    /// 侧栏可能被遮住或随应用隐藏，提示统一从菜单栏图标弹出。
    func showNotice(_ text: String) {
        guard let button = statusItem.button else { return }
        notice?.close()
        let label = NSTextField(labelWithString: text)
        let content = NSStackView(views: [label])
        content.edgeInsets = NSEdgeInsets(top: 10, left: 14, bottom: 10, right: 14)
        let popover = NSPopover()
        popover.contentViewController = NSViewController()
        popover.contentViewController?.view = content
        popover.behavior = .transient
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        notice = popover
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak popover] in popover?.close() }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(ActionItem("显示 StitchWindow") { [controller] in controller.showMain() })
        menu.addItem(.separator())

        let themes = NSMenu()
        for theme in Theme.allCases {
            themes.addItem(ActionItem(theme.title, isOn: controller.preferences.theme == theme) { [controller] in
                controller.setTheme(theme)
            })
        }
        let themeItem = NSMenuItem(title: "外观", action: nil, keyEquivalent: "")
        themeItem.submenu = themes
        menu.addItem(themeItem)
        menu.addItem(ActionItem("设置…") { [showSettings] in showSettings() })
        if let release = controller.updates.available {
            menu.addItem(ActionItem("更新到 \(release.version) 并重启") { [controller] in controller.updates.install() })
        }
        menu.addItem(.separator())
        menu.addItem(ActionItem("退出 StitchWindow") { NSApp.terminate(nil) })
    }

    /// 模板图像只有一种颜色，缝线在两块图形之间的空隙里显现。
    private static let icon: NSImage = {
        let mark = NSSize(width: 16, height: 16 / ProductMark.aspectRatio)
        let icon = NSImage(size: mark, flipped: false) { area in
            ProductMark.draw(in: area, shapes: .black, stitches: .black)
            return true
        }
        icon.isTemplate = true
        return icon
    }()
}
