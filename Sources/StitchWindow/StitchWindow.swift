import AppKit
import StitchWindowCore

/// 本进程的 StitchWindow 窗口：底板、侧栏和管理其中应用的控制器。
///
/// 每个窗口各用一个进程。台前调度把同一进程的窗口归在一起，两块底板同属一个进程时，收起一个会带走另一个。
@MainActor
final class StitchWindow {
    let settings: AppSettings
    let controller: StitchController
    private(set) lazy var host = HostPanelController(controller: controller, actions: self)
    /// 其他窗口，由主进程告知。
    private var others: [WindowSummary] = []
    private let report: (WindowReport) -> Void
    var onChange: () -> Void = {}

    init(settings: AppSettings, entry: WindowEntry, report: @escaping (WindowReport) -> Void) {
        self.settings = settings
        self.report = report
        controller = StitchController(settings: settings, entry: entry)
        controller.delegate = self
        host.panel.onUse = { [weak self] in self?.stitchDidFocus() }
    }

    /// 执行主进程的请求。`relayed` 表示用户操作的是另一个进程的界面。
    func perform(_ command: WindowCommand, relayed: Bool) {
        switch command {
        case .start(_, let waiting, let origin, let hidden, let parked):
            if let origin { controller.place(at: origin) }
            reload()
            controller.start(waiting: waiting, relayed: relayed, hidden: hidden, parked: parked)
        case .update(let theme, let others, let release):
            settings.follow(theme: theme)
            // 主进程的窗口与更新程序在一起，不需要转达。
            if relayed { settings.updates.follow(release) }
            self.others = others
            reload()
        case .show: controller.showMain(relayed: relayed)
        case .press(let position): controller.press(position: position, relayed: relayed)
        case .cycle(let forward, let throughWindows):
            controller.cycle(forward: forward, throughWindows: throughWindows, relayed: relayed)
        case .receive(let path, let hidden, let opening):
            controller.receive(URL(fileURLWithPath: path), hidden: hidden, opening: opening, relayed: relayed)
        case .handOver(let id):
            let origin = controller.clientOrigin
            controller.handOver(id) { [report] in report(.handedOver(id: id, path: $0.path, origin: origin, hidden: $1)) }
        case .letGo(let id): controller.letGo(id)
        case .retire: report(.retired(hidden: shutdown(handingOver: true)))
        }
    }

    /// 恢复被隐藏的应用并收起底板。之后不能再使用，重新打开时另建一个。
    @discardableResult
    func shutdown(handingOver: Bool = false) -> [String] {
        let hidden = controller.shutdown(handingOver: handingOver)
        host.apply(mode: .hidden, frame: nil, dragging: false)
        return hidden
    }

    func reload() {
        host.reload()
        DockIcon.show(controller.apps.map(\.entry.path), distinct: !others.isEmpty)
    }

    /// 只有一个应用时移到新窗口没有变化。
    private func moveItems(for id: String) -> [RailMenu.Entry] {
        var items: [RailMenu.Entry] = others.filter { !$0.apps.isEmpty }.map { other in
            .item("移到「\(other.title)」") { [report] in report(.move(id: id, to: other.id)) }
        }
        if controller.apps.count > 1 { items.append(.item("移到新窗口") { [report] in report(.move(id: id, to: nil)) }) }
        return items
    }

    /// 侧栏空白处和 Dock 图标的菜单共用。
    private var windowActions: [(title: String, report: WindowReport)] {
        [("新建窗口", .open)] + (others.isEmpty ? [] : [("关闭这个窗口", .close)])
    }

    private func rename() {
        let entry = controller.entry
        host.rail.openRename(entry.name ?? "", placeholder: entry.automaticTitle) { [controller] in controller.rename($0) }
    }

    /// Dock 菜单由系统绘制。
    func dockItems() -> [NSMenuItem] {
        windowActions.map { action in ActionItem(action.title) { [report] in report(action.report) } }
    }
}

extension StitchWindow: StitchControllerDelegate {
    func stitchDidChange() {
        reload()
        onChange()
    }

    func stitchSave() { report(.changed(controller.entry)) }
    func stitchDidFocus() { report(.focused) }
    func stitchDidEmpty() { report(.emptied) }
    var stitchHostedIDs: [String] { controller.apps.map(\.id) + others.flatMap(\.apps) }

    func stitchTakeOver(_ id: String, dropped: Bool) -> Bool {
        guard others.contains(where: { $0.apps.contains(id) }) else { return false }
        report(.claim(id: id, dropped: dropped))
        // 拖进来的窗口已经由系统放进当前分组，照常添加。
        return !dropped
    }

    func stitchApplyHost(mode: HostMode, frame: CGRect?, dragging: Bool) {
        host.apply(mode: mode, frame: frame, dragging: dragging)
    }

    func stitchOrderHost(below windowNumber: Int) { host.order(below: windowNumber) }
    var stitchPanel: NSPanel { host.panel }
    var stitchRail: RailView { host.rail }
    func stitchSetGrouped(_ grouped: Bool) { host.setGrouped(grouped) }
    func stitchShowNotice(_ text: String) { report(.notice(text)) }
}

extension StitchWindow: RailViewDelegate {
    func railShowApps() { host.showAddPanel { [controller] in DialogPresenter.chooseApp(for: controller) } }
    func railShowSettings() { report(.showSettings) }
    func railShowUpdate() { host.showUpdate() }
    func railMenuItems(for id: String?) -> [RailMenu.Entry] {
        id.map(moveItems) ?? windowActions.map { action in .item(action.title) { [report] in report(action.report) } }
    }
    var railHasMenu: Bool { true }
    func railShowMenu() {
        let rename = RailMenu.Entry.item("重命名当前窗口分组") { [weak self] in self?.rename() }
        host.rail.openMenu([
            .item("新建窗口") { [report] in report(.open) }, rename, .separator,
            .item("退出 StitchWindow") { [report] in report(.quit) }
        ], name: controller.entry.title)
    }
    func railCaptureKeys(_ keys: [Int: () -> Void]?) { settings.captureKeys(keys, for: host.rail.popupMenu) }
}

/// 有多个窗口时，Dock 图标里放上这个窗口的前几个应用，一眼就能区分。
@MainActor
enum DockIcon {
    private static var shown: [String] = []

    static func show(_ paths: [String], distinct: Bool) {
        let next = distinct ? Array(paths.prefix(4)) : []
        guard next != shown else { return }
        shown = next
        NSApp.applicationIconImage = image(for: next, distinct: distinct)
    }

    /// 为空时使用应用自己的图标。
    static func image(for paths: [String], distinct: Bool) -> NSImage? {
        guard distinct, !paths.isEmpty else { return nil }
        return image(paths.prefix(4).map { NSWorkspace.shared.icon(forFile: $0) })
    }

    /// 沿用应用图标的底色和缝线，把右边的窗口放大，里面换成这个窗口的应用。尺寸按 1024 点画布计算。
    static func image(_ icons: [NSImage]) -> NSImage {
        NSImage(size: NSSize(width: 1024, height: 1024), flipped: false) { _ in
            func color(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> NSColor {
                NSColor(srgbRed: red / 255, green: green / 255, blue: blue / 255, alpha: 1)
            }
            let plate = NSBezierPath(roundedRect: NSRect(x: 100, y: 100, width: 824, height: 824), xRadius: 186, yRadius: 186)
            NSGradient(starting: color(42, 79, 180), ending: color(91, 134, 240))?.draw(in: plate, angle: 90)
            let pane = NSRect(x: 236, y: 184, width: 620, height: 656)
            NSColor.white.setFill()
            NSBezierPath(roundedRect: pane, xRadius: 120, yRadius: 120).fill()
            let stitches = NSBezierPath()
            for y in stride(from: pane.midY - 200, through: pane.midY + 200, by: 100) {
                stitches.move(to: NSPoint(x: pane.minX - 62, y: y - 14))
                stitches.line(to: NSPoint(x: pane.minX + 26, y: y + 14))
            }
            stitches.lineWidth = 26
            stitches.lineCapStyle = .round
            color(255, 179, 71).setStroke()
            stitches.stroke()
            for (icon, slot) in zip(icons, slots(icons.count, in: NSRect(x: 282, y: 240, width: 544, height: 544))) {
                icon.draw(in: slot)
            }
            return true
        }
    }

    private static func slots(_ count: Int, in area: NSRect) -> [NSRect] {
        guard count > 1 else { return [area.insetBy(dx: 30, dy: 30)] }
        let side = area.width / 2
        return (0..<count).map { index in
            // 只有一行时上下居中，第三个单独一行时左右居中。
            let row = CGFloat(index / 2), column = CGFloat(index % 2)
            let x = count == 3 && index == 2 ? area.midX - side / 2 : area.minX + column * side
            let y = count == 2 ? area.midY - side / 2 : area.midY - row * side
            return NSRect(x: x, y: y, width: side, height: side)
        }
    }
}
