import AppKit
import StitchWindowCore

/// 新增面板里的一个应用。
struct AddChoice {
    let id: String
    let name: String
    let icon: NSImage?
    let url: URL
}

/// 新增按钮的面板，列出可以加入的应用。选中的图标飞进侧栏。
@MainActor
final class AddPanel: GrowthPanel {
    /// 面板需要侧栏配合的部分，坐标都是屏幕坐标。
    struct Rail {
        /// 新增按钮的中心。
        let button: () -> CGPoint
        /// 加入应用，返回它在侧栏里的中心。图标落下前侧栏先空着这个位置。
        let insert: (_ bundleID: String, _ url: URL) -> CGPoint?
        let land: () -> Void
    }

    private struct Flight {
        let layer: CALayer
        let start: CGPoint
        let end: CGPoint
        var elapsed: TimeInterval = 0
    }

    private static let flightTime: TimeInterval = 0.34

    private let rail: Rail
    private var flight: Flight?

    init(host: NSRect, choices: [AddChoice], palette: Palette, rail: Rail, onChooseOther: (() -> Void)?, onClose: @escaping () -> Void) {
        self.rail = rail
        let list = AddList(apps: choices, showsOther: onChooseOther != nil, palette: palette)
        super.init(
            title: "添加应用", host: host, palette: palette, width: 228, content: list, showsPlus: true,
            button: rail.button, onClose: onClose
        )
        list.onPick = { [weak self] app, icon in self?.pick(app, from: icon) }
        list.onChooseOther = { [weak self] in
            self?.close()
            onChooseOther?()
        }
    }

    override func willClose() {
        if flight != nil { rail.land() }
        flight = nil
    }

    static func candidates(excluding hosted: [String]) -> [AddChoice] {
        AppScanner.runningApps()
            .filter { $0.bundleURL != nil && !hosted.contains($0.bundleIdentifier ?? "") }
            .sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
            .compactMap { app in
                guard let id = app.bundleIdentifier, let url = app.bundleURL else { return nil }
                return AddChoice(id: id, name: app.localizedName ?? "", icon: app.icon, url: url)
            }
    }

    // MARK: - 选中

    private func pick(_ app: AddChoice, from icon: NSRect) {
        guard flight == nil, isOpening else { return }
        content.isEnabled = false
        guard let landing = rail.insert(app.id, app.url) else { return close() }
        let layer = view.makeFlyingIcon(app.icon)
        flight = Flight(
            layer: layer, start: CGPoint(x: icon.midX, y: icon.midY),
            end: CGPoint(x: landing.x - panel.frame.minX, y: panel.frame.maxY - landing.y)
        )
        clock.start()
    }

    override func animate(by time: TimeInterval) -> Bool {
        guard var flight else { return false }
        flight.elapsed += NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? Self.flightTime : time
        let progress = min(flight.elapsed / Self.flightTime, 1)
        view.moveFlyingIcon(flight.layer, from: flight.start, to: flight.end, progress: progress)
        if progress > 0.55 { close() }
        self.flight = flight
        guard progress >= 1 else { return true }
        rail.land()
        flight.layer.removeFromSuperlayer()
        self.flight = nil
        return false
    }
}

/// 面板里的应用列表。
@MainActor
final class AddList: NSView, GrowthContent {
    static let iconSize: CGFloat = 26
    private static let rowHeight: CGFloat = 36
    private static let padding: CGFloat = 8
    private var footer: CGFloat { other.isHidden ? 0 : 45 }

    /// 第二个参数是图标在面板视图里的位置。
    var onPick: ((AddChoice, NSRect) -> Void)?
    var onChooseOther: (() -> Void)?
    var isEnabled = true { didSet { rows.forEach { $0.isEnabled = isEnabled } } }
    private let scroll = NSScrollView()
    private let line = NSView()
    private var rows: [AddRow] = []
    private let other: AddRow

    var preferredHeight: CGFloat { Self.padding * 2 + CGFloat(rows.count - 1) * Self.rowHeight + footer }

    init(apps: [AddChoice], showsOther: Bool, palette: Palette) {
        weak var target: AddList?
        other = AddRow(title: "选择其他应用…", icon: nil, palette: palette) { _ in target?.onChooseOther?() }
        super.init(frame: .zero)
        target = self
        other.isHidden = !showsOther
        let list = FlippedView()
        let appRows = apps.map { app in
            AddRow(title: app.name, icon: app.icon, palette: palette) { [weak self] row in
                guard let self, let view = self.superview else { return }
                self.onPick?(app, row.convert(row.iconFrame, to: view))
                row.isTaken = true
            }
        }
        for (index, row) in appRows.enumerated() {
            row.frame = NSRect(x: Self.padding, y: CGFloat(index) * Self.rowHeight + 1, width: 0, height: Self.rowHeight - 2)
            row.autoresizingMask = .width
            list.addSubview(row)
        }
        rows = appRows + [other]
        list.frame.size.height = CGFloat(appRows.count) * Self.rowHeight
        scroll.documentView = list
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.scrollerStyle = .overlay
        line.wantsLayer = true
        line.layer?.backgroundColor = palette.separator.cgColor
        [scroll, line, other].forEach(addSubview)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        let inner = bounds.width - Self.padding * 2
        let bottom = bounds.height - Self.padding - footer
        line.isHidden = rows.count == 1 || other.isHidden
        scroll.frame = NSRect(x: 0, y: Self.padding, width: bounds.width, height: max(0, bottom - Self.padding))
        scroll.documentView?.setFrameSize(NSSize(width: bounds.width, height: scroll.documentView?.frame.height ?? 0))
        for row in rows where row !== other { row.setFrameSize(NSSize(width: inner, height: Self.rowHeight - 2)) }
        line.frame = NSRect(x: 14, y: bottom + 5, width: bounds.width - 28, height: 1)
        other.frame = NSRect(x: Self.padding, y: bottom + 11, width: inner, height: Self.rowHeight - 2)
    }
}

private final class FlippedView: NSView {
    override var isFlipped: Bool { true }
}

private final class AddRow: DrawnButton {
    private let icon: NSImage?
    /// 图标已经飞走。
    var isTaken = false { didSet { needsDisplay = true } }
    var iconFrame: NSRect { NSRect(x: 7, y: (bounds.height - AddList.iconSize) / 2, width: AddList.iconSize, height: AddList.iconSize) }

    init(title: String, icon: NSImage?, palette: Palette, handler: @escaping (AddRow) -> Void) {
        self.icon = icon
        super.init(title: title, type: .momentaryPushIn, palette: palette) { button in
            (button as? AddRow).map(handler)
        }
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var shape: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: 10, yRadius: 10) }

    override func draw(_ dirtyRect: NSRect) {
        if (isHovering || isHighlighted), isEnabled {
            palette.popupHover.setFill()
            shape.fill()
        }
        if !isTaken {
            icon?.draw(in: iconFrame, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil)
        }
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let label = NSMutableAttributedString(attributedString: text(
            title, size: 13, weight: .medium, color: icon == nil ? palette.accent : palette.text.withAlphaComponent(isTaken ? 0.4 : 1)
        ))
        label.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: label.length))
        let x: CGFloat = icon == nil ? 9 : iconFrame.maxX + 9
        let height = label.size().height
        label.draw(in: NSRect(x: x, y: (bounds.height - height) / 2, width: bounds.width - x - 8, height: height))
    }
}
