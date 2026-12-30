import AppKit
import Carbon.HIToolbox
import StitchWindowCore

/// 侧栏的菜单，与悬停时的窗口列表同一样式。右键图标、空白处或点产品图标时打开。
///
/// 面板不取得键盘焦点，正在使用的应用不会失去输入状态。方向键、回车和 Esc 只在菜单打开时由本应用接收。
@MainActor
final class RailMenu {
    enum Entry {
        case item(String, isOn: Bool = false, action: () -> Void)
        case separator
    }

    private static let rowHeight: CGFloat = 30
    private static let separatorHeight: CGFloat = 9
    private static let header: CGFloat = 26
    private static let padding: CGFloat = 6
    private static let maxWidth: CGFloat = 300
    private static let inset = PopupCard.inset

    private let view = RailMenuView()
    private lazy var panel: DragPanel = {
        let panel = DragPanel(view: view)
        panel.ignoresMouseEvents = false
        panel.title = "菜单"
        return panel
    }()
    private var rows: [WindowRow] = []
    private var monitors: [Any] = []
    private var observer: NSObjectProtocol?
    private var pressedAt = NSPoint.zero
    private weak var owner: NSView?
    /// 最近一次在菜单外按下鼠标而收起的时间。
    private var dismissedAt: TimeInterval?
    /// 打开时接收按键，收起时归还。
    var captureKeys: ([Int: () -> Void]?) -> Void = { _ in }

    var isOpen: Bool { panel.isVisible }

    /// 有 `cell` 时从图标旁边缝出来，没有时出现在指针的位置。
    func open(_ entries: [Entry], name: String?, for cell: NSView?, palette: Palette) {
        close()
        guard !entries.isEmpty else { return }
        let header = name == nil ? 0 : Self.header
        var height: CGFloat = 0
        var places: [(entry: Entry, y: CGFloat)] = []
        for entry in entries {
            places.append((entry, height))
            if case .separator = entry { height += Self.separatorHeight } else { height += Self.rowHeight }
        }
        var lines: [CGFloat] = []
        rows = []
        for (entry, y) in places {
            switch entry {
            case .separator: lines.append(y + Self.separatorHeight / 2)
            case .item(let title, let isOn, let action):
                let row = WindowRow(title: title, isCurrent: isOn, palette: palette) { [weak self] in
                    // 先收起再执行，操作可能立即改变侧栏或前台。
                    self?.close()
                    action()
                }
                row.onHover = { [weak self, weak row] in self?.select($0 ? row : nil) }
                row.frame.origin.y = y
                rows.append(row)
            }
        }
        let width = min(max(rows.map(\.fittingWidth).max() ?? 0, name.map(PopupCard.headerWidth) ?? 0, 150), Self.maxWidth)
        let edge = Self.inset + Self.padding
        let size = NSSize(width: width + edge * 2, height: height + header + edge * 2)
        for row in rows {
            row.frame = NSRect(x: edge, y: size.height - edge - header - row.frame.minY - Self.rowHeight, width: width, height: Self.rowHeight)
        }

        pressedAt = NSEvent.mouseLocation
        owner = cell
        let place = cell.flatMap { PopupCard.place(size, beside: $0) }
        let corner = place?.origin ?? NSPoint(x: pressedAt.x - Self.inset + 2, y: pressedAt.y - size.height + Self.inset - 2)
        let origin = PopupCard.fit(corner, size: size, near: pressedAt)
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        view.show(rows, name: name, lines: lines.map { size.height - edge - header - $0 }, seamY: place.map { $0.seam - origin.y }, palette: palette)
        panel.orderFrontRegardless()
        watch()
        captureKeys([
            kVK_Escape: { [weak self] in self?.close() },
            kVK_DownArrow: { [weak self] in self?.step(1) },
            kVK_UpArrow: { [weak self] in self?.step(-1) },
            kVK_Return: { [weak self] in self?.pickSelected() },
            kVK_ANSI_KeypadEnter: { [weak self] in self?.pickSelected() }
        ])
    }

    func close() {
        guard isOpen else { return }
        monitors.forEach(NSEvent.removeMonitor)
        monitors = []
        if let observer { NSWorkspace.shared.notificationCenter.removeObserver(observer) }
        observer = nil
        captureKeys(nil)
        panel.orderOut(nil)
    }

    /// 菜单是不是刚被这次按下收起的。再点一次打开它的按钮时只收起，不重新打开。
    func wasDismissed(for cell: NSView, by press: TimeInterval?) -> Bool { press != nil && press == dismissedAt && owner === cell }

    // MARK: - 选择

    private func select(_ row: WindowRow?) { rows.forEach { $0.isHighlighted = $0 === row } }

    private func step(_ offset: Int) {
        guard !rows.isEmpty else { return }
        let current = rows.firstIndex(where: \.isHighlighted)
        let next = current.map { ($0 + offset + rows.count) % rows.count } ?? (offset > 0 ? 0 : rows.count - 1)
        select(rows[next])
    }

    private func pickSelected() { rows.first(where: \.isHighlighted)?.pick() }

    private func row(at point: NSPoint) -> WindowRow? {
        let local = view.convert(panel.convertPoint(fromScreen: point), from: nil)
        return rows.first { $0.frame.contains(local) }
    }

    /// 点到菜单以外的任何地方都收起，点击本身照常生效。
    private func watch() {
        let presses: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: presses) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            },
            NSEvent.addLocalMonitorForEvents(matching: presses.union([.rightMouseDragged, .rightMouseUp])) { [weak self] event in
                MainActor.assumeIsolated { self?.handle(event) }
                return event
            }
        ].compactMap { $0 }
        observer = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.close() }
        }
    }

    private func handle(_ event: NSEvent) {
        switch event.type {
        // 和系统菜单一样，可以按住右键拖到某一项再松开。
        case .rightMouseDragged: select(row(at: NSEvent.mouseLocation))
        case .rightMouseUp:
            let point = NSEvent.mouseLocation
            if hypot(point.x - pressedAt.x, point.y - pressedAt.y) > 5 { row(at: point)?.pick() }
        default:
            guard event.window !== panel || !view.contains(event.locationInWindow) else { return }
            dismissedAt = event.timestamp
            close()
        }
    }
}

private final class RailMenuView: NSView {
    private var name: String?
    private var lines: [CGFloat] = []
    private var seamY: CGFloat?
    private var palette = Palette.light

    func show(_ rows: [WindowRow], name: String?, lines: [CGFloat], seamY: CGFloat?, palette: Palette) {
        (self.name, self.lines, self.seamY, self.palette) = (name, lines, seamY, palette)
        subviews.forEach { $0.removeFromSuperview() }
        rows.forEach(addSubview)
        needsDisplay = true
    }

    func contains(_ point: NSPoint) -> Bool { bounds.insetBy(dx: PopupCard.inset, dy: PopupCard.inset).contains(point) }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .menu }
    override func accessibilityLabel() -> String? { name ?? "StitchWindow" }

    override func draw(_ dirtyRect: NSRect) {
        PopupCard.draw(in: bounds, name: name, seamY: seamY, palette: palette)
        // 深色下分隔线的颜色与面板太接近，用文字颜色调淡。
        palette.text.withAlphaComponent(0.12).setFill()
        for y in lines { NSRect(x: PopupCard.inset + 14, y: y.rounded() - 0.5, width: bounds.width - (PopupCard.inset + 14) * 2, height: 1).fill() }
    }
}
