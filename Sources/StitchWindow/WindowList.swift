import AppKit
import StitchWindowCore

/// 应用有多扇窗口时，悬停图标列出它们的标题，点一行直接切过去。
@MainActor
final class WindowList {
    private static let rowHeight: CGFloat = 30
    private static let header: CGFloat = 26
    private static let padding: CGFloat = 6
    private static let maxWidth: CGFloat = 300
    private static let inset = PopupCard.inset
    /// 从图标移到列表要经过一段空隙，稍等再收起。
    private static let grace: TimeInterval = 0.22

    private let view = WindowListView()
    private lazy var panel: DragPanel = {
        let panel = DragPanel(view: view)
        panel.ignoresMouseEvents = false
        return panel
    }()
    private weak var owner: NSView?
    private var closing: DispatchWorkItem?

    init() {
        view.onHover = { [weak self] isInside in
            if isInside { self?.closing?.cancel() } else { self?.scheduleHide() }
        }
    }

    func isShown(for cell: NSView) -> Bool { owner === cell && panel.isVisible }

    func show(_ app: HostedApp, for cell: NSView, palette: Palette, onPick: @escaping (Int) -> Void) {
        guard let window = cell.window else { return }
        closing?.cancel()
        owner = cell
        let rows = app.windows.map { item in
            WindowRow(title: item.title.isEmpty ? app.name : item.title, isCurrent: item.id == app.currentWindow, palette: palette) {
                onPick(item.id)
            }
        }
        let width = min(max(rows.map(\.fittingWidth).max() ?? 0, 150), Self.maxWidth)
        let size = NSSize(
            width: width + Self.padding * 2 + Self.inset * 2,
            height: CGFloat(rows.count) * Self.rowHeight + Self.header + Self.padding * 2 + Self.inset * 2
        )
        let center = window.convertPoint(toScreen: cell.convert(NSPoint(x: cell.bounds.midX, y: cell.bounds.midY), to: nil))
        var origin = NSPoint(x: center.x + 48 - Self.inset, y: center.y - size.height / 2)
        if let visible = window.screen?.visibleFrame {
            origin.y = min(max(origin.y, visible.minY - Self.inset), visible.maxY - size.height + Self.inset)
        }
        panel.setFrame(NSRect(origin: origin, size: size), display: false)
        view.show(rows, name: app.name, seamY: center.y - origin.y, palette: palette,
                  metrics: (Self.inset, Self.padding, Self.header, Self.rowHeight))
        panel.orderFrontRegardless()
    }

    func hide(for cell: NSView) {
        if owner === cell { scheduleHide() }
    }

    func close() {
        closing?.cancel()
        owner = nil
        panel.orderOut(nil)
    }

    private func scheduleHide() {
        closing?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.close() }
        closing = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.grace, execute: work)
    }
}

private final class WindowListView: NSView {
    var onHover: ((Bool) -> Void)?
    private var name = ""
    private var seamY: CGFloat = 0
    private var inset: CGFloat = 0
    private var palette = Palette.light
    private var area: NSTrackingArea?

    func show(_ rows: [WindowRow], name: String, seamY: CGFloat, palette: Palette,
              metrics: (inset: CGFloat, padding: CGFloat, header: CGFloat, row: CGFloat)) {
        self.name = name
        self.seamY = seamY
        self.palette = palette
        inset = metrics.inset
        subviews.forEach { $0.removeFromSuperview() }
        let left = inset + metrics.padding
        for (index, row) in rows.enumerated() {
            row.frame = NSRect(
                x: left, y: bounds.height - left - metrics.header - CGFloat(index + 1) * metrics.row,
                width: bounds.width - left * 2, height: metrics.row
            )
            addSubview(row)
        }
        needsDisplay = true
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(next)
        area = next
    }

    override func mouseEntered(with event: NSEvent) { onHover?(true) }
    override func mouseExited(with event: NSEvent) { onHover?(false) }

    override func draw(_ dirtyRect: NSRect) { PopupCard.draw(in: bounds, name: name, seamY: seamY, palette: palette) }
}

/// 从侧栏图标旁弹出的卡片：窗口列表、菜单和重命名共用。
@MainActor
enum PopupCard {
    /// 面板边缘留给投影和缝线。
    static let inset: CGFloat = 16

    static func draw(in bounds: NSRect, name: String?, seamY: CGFloat?, palette: Palette) {
        let card = bounds.insetBy(dx: inset, dy: inset)
        let shape = NSBezierPath(roundedRect: card, xRadius: 10, yRadius: 10)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(palette.isDark ? 0.45 : 0.18)
        shadow.shadowBlurRadius = 9
        shadow.shadowOffset = NSSize(width: 0, height: -3)
        shadow.set()
        palette.popup.setFill()
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        palette.separator.setStroke()
        shape.stroke()

        // 与名称标签一致的缝线，从图标一侧缝到卡片上。
        if let seamY {
            let thread = NSBezierPath()
            thread.lineWidth = 2.4
            thread.lineCapStyle = .round
            for offset: CGFloat in [6.5, -2, -10.5] {
                thread.move(to: NSPoint(x: card.minX - 8, y: seamY + offset))
                thread.line(to: NSPoint(x: card.minX + 7, y: seamY + offset + 4))
            }
            palette.seam.setStroke()
            thread.stroke()
        }

        guard let name else { return }
        header(name, color: palette.secondaryText).draw(with: NSRect(x: card.minX + 20, y: card.maxY - 24, width: card.width - 34, height: 15),
                   options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }

    private static func header(_ name: String, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: name, attributes: [.font: NSFont.systemFont(ofSize: 11, weight: .semibold), .foregroundColor: color])
    }

    /// 完整显示顶部名称需要的内容宽度。
    static func headerWidth(_ name: String) -> CGFloat { ceil(header(name, color: .black).size().width) + 24 }

    /// 从 `cell` 旁边缝出来时的位置，`seam` 是缝线的屏幕高度。
    static func place(_ size: NSSize, beside cell: NSView) -> (origin: NSPoint, seam: CGFloat)? {
        guard let window = cell.window else { return nil }
        let center = window.convertPoint(toScreen: cell.convert(NSPoint(x: cell.bounds.midX, y: cell.bounds.midY), to: nil))
        return (NSPoint(x: center.x + 48 - inset, y: center.y + 34 - size.height + inset), center.y)
    }

    /// 不让卡片超出 `point` 所在的屏幕。
    static func fit(_ origin: NSPoint, size: NSSize, near point: NSPoint) -> NSPoint {
        guard let visible = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame else { return origin }
        return NSPoint(
            x: min(max(origin.x, visible.minX - inset), visible.maxX - size.width + inset),
            y: min(max(origin.y, visible.minY - inset), visible.maxY - size.height + inset)
        )
    }
}

/// 卡片里的一行。
final class WindowRow: NSView {
    private let title: String
    private let isCurrent: Bool
    private let palette: Palette
    private let onPick: () -> Void
    /// 菜单里由菜单决定哪一行亮起，键盘和指针共用。
    var onHover: ((Bool) -> Void)?
    var isHighlighted = false { didSet { if isHighlighted != oldValue { needsDisplay = true } } }
    private var area: NSTrackingArea?

    init(title: String, isCurrent: Bool, palette: Palette, onPick: @escaping () -> Void) {
        self.title = title
        self.isCurrent = isCurrent
        self.palette = palette
        self.onPick = onPick
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    private var label: NSAttributedString {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        return NSAttributedString(string: title, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: isCurrent ? .semibold : .medium),
            .foregroundColor: palette.text, .paragraphStyle: style
        ])
    }

    var fittingWidth: CGFloat { ceil(label.size().width) + 26 }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let area { removeTrackingArea(area) }
        let next = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(next)
        area = next
    }

    override func mouseEntered(with event: NSEvent) { hover(true) }
    override func mouseExited(with event: NSEvent) { hover(false) }
    private func hover(_ isInside: Bool) {
        if let onHover { onHover(isInside) } else { isHighlighted = isInside }
    }

    func pick() { onPick() }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }
    override func mouseDown(with event: NSEvent) { NSApp.preventWindowOrdering() }
    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onPick() }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityLabel() -> String? { title }
    override func accessibilityPerformPress() -> Bool {
        onPick()
        return true
    }

    override func draw(_ dirtyRect: NSRect) {
        if isHighlighted {
            palette.popupHover.setFill()
            NSBezierPath(roundedRect: bounds.insetBy(dx: 0, dy: 1), xRadius: 7, yRadius: 7).fill()
        }
        if isCurrent {
            palette.accent.setFill()
            NSBezierPath(ovalIn: NSRect(x: 5, y: bounds.midY - 2.5, width: 5, height: 5)).fill()
        }
        let text = label
        let height = ceil(text.size().height)
        text.draw(with: NSRect(x: 14, y: (bounds.height - height) / 2, width: bounds.width - 22, height: height),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
    }
}
