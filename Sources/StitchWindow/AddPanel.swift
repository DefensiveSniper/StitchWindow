import AppKit
import StitchWindowCore

/// 从侧栏的新增按钮向右长出的面板，列出可以加入的应用。
///
/// 按钮与面板是同一个形状：先向右伸出，再上下展开；关闭时原路缩回。选中的图标飞进侧栏。
@MainActor
final class AddPanel {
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

    private static let width: CGFloat = 228
    private static let shadowRoom: CGFloat = 40
    private static let flightTime: TimeInterval = 0.34

    private let rail: Rail
    private let hostFrame: NSRect
    private let onChooseOther: () -> Void
    private let onClose: () -> Void
    private let panel: NSPanel
    private let view: GrowthView
    private lazy var clock = FrameClock(view: view) { [weak self] in self?.advance(by: $0) }
    private var monitors: [Any] = []
    private var isOpening = true
    private var isClosed = false
    private var flight: Flight?
    private var right: Spring
    private var top: Spring
    private var bottom: Spring
    /// 完全展开时面板的上下边。
    private let extent: ClosedRange<CGFloat>

    init(host: NSRect, hosted: [String], palette: Palette, rail: Rail, onChooseOther: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.rail = rail
        hostFrame = host
        self.onChooseOther = onChooseOther
        self.onClose = onClose
        let room = Self.shadowRoom
        let frame = NSRect(
            x: host.minX, y: host.minY - room, width: Metrics.railWidth + Self.width + room, height: host.height + room * 2
        )
        view = GrowthView(frame: NSRect(origin: .zero, size: frame.size), palette: palette)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllApplications, .fullScreenNone]
        panel.title = "添加应用"
        panel.contentView = view

        let button = CGPoint(x: rail.button().x - frame.minX, y: frame.maxY - rail.button().y)
        let shown = AddList(apps: Self.candidates(excluding: hosted), palette: palette)
        let height = min(shown.preferredHeight, host.height - 20)
        // 尽量让按钮靠近面板下部，同时不超出底板。
        let lowest = room + host.height - 10 - height
        let highest = room + 10
        let start = max(min(button.y - min(height * 0.8, height - 40), lowest), highest)
        extent = min(start, button.y - 34)...max(start + height, button.y + 34)
        right = Spring(position: button.x + GrowthView.half)
        top = Spring(position: button.y - GrowthView.half)
        bottom = Spring(position: button.y + GrowthView.half)

        shown.onPick = { [weak self] app, icon in self?.pick(app, from: icon) }
        shown.onChooseOther = { [weak self] in
            self?.close()
            self?.onChooseOther()
        }
        view.install(shown, frame: NSRect(
            x: Metrics.railWidth - 2, y: extent.lowerBound, width: Self.width, height: extent.upperBound - extent.lowerBound
        ))
        view.onClose = { [weak self] in self?.close() }
    }

    func open() {
        panel.appearance = view.palette.isDark ? NSAppearance(named: .darkAqua) : NSAppearance(named: .aqua)
        advance(by: 0)
        panel.orderFrontRegardless()
        clock.start()
        // 点到面板以外的任何地方都收回，点击本身照常生效。
        monitors = [
            NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in
                MainActor.assumeIsolated { self?.close() }
            },
            NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let isInside = event.window === self.panel
                        && self.view.contains(self.view.convert(event.locationInWindow, from: nil))
                    if !isInside { self.close() }
                }
                return event
            }
        ].compactMap { $0 }
    }

    func close() {
        guard isOpening else { return }
        isOpening = false
        view.list?.isEnabled = false
        clock.start()
    }

    /// 底板移动、隐藏或改变大小时，位置不再成立。
    func hostChanged(to frame: NSRect?) {
        guard let frame, frame.isClose(to: hostFrame, within: 1) else { return finish() }
    }

    private func finish() {
        guard !isClosed else { return }
        isClosed = true
        clock.stop()
        monitors.forEach(NSEvent.removeMonitor)
        if flight != nil { rail.land() }
        flight = nil
        panel.orderOut(nil)
        onClose()
    }

    private static func candidates(excluding hosted: [String]) -> [NSRunningApplication] {
        AppScanner.runningApps()
            .filter { $0.bundleURL != nil && !hosted.contains($0.bundleIdentifier ?? "") }
            .sorted { ($0.localizedName ?? "").localizedStandardCompare($1.localizedName ?? "") == .orderedAscending }
    }

    // MARK: - 选中

    private func pick(_ app: NSRunningApplication, from icon: NSRect) {
        guard flight == nil, isOpening, let id = app.bundleIdentifier, let url = app.bundleURL else { return }
        view.list?.isEnabled = false
        guard let landing = rail.insert(id, url) else { return close() }
        let layer = view.makeFlyingIcon(app.icon)
        flight = Flight(
            layer: layer, start: CGPoint(x: icon.midX, y: icon.midY),
            end: CGPoint(x: landing.x - panel.frame.minX, y: panel.frame.maxY - landing.y)
        )
        clock.start()
    }

    // MARK: - 逐帧

    private func advance(by time: TimeInterval) {
        let isSimplified = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let anchor = rail.button()
        let button = CGPoint(x: anchor.x - panel.frame.minX, y: panel.frame.maxY - anchor.y)
        let half = GrowthView.half
        let join = Metrics.railWidth - 2

        // 伸出一段后才上下展开；缩回时先收拢高度。
        let isWide = right.position > join + 36
        let isTall = bottom.position - top.position > 96
        let targets: (right: CGFloat, top: CGFloat, bottom: CGFloat) = isOpening
            ? (join + Self.width, isWide ? extent.lowerBound : button.y - half, isWide ? extent.upperBound : button.y + half)
            : (isTall ? join + Self.width * 0.7 : button.x + half, button.y - half, button.y + half)
        if isSimplified {
            right = Spring(position: isOpening ? join + Self.width : button.x + half)
            top = Spring(position: isOpening ? extent.lowerBound : button.y - half)
            bottom = Spring(position: isOpening ? extent.upperBound : button.y + half)
        } else {
            right.advance(to: targets.right, by: time)
            top.advance(to: targets.top, by: time)
            bottom.advance(to: targets.bottom, by: time)
        }
        view.update(button: button, join: join, right: right.position, top: top.position, bottom: bottom.position, extent: extent)

        if var flight {
            flight.elapsed += isSimplified ? Self.flightTime : time
            let progress = min(flight.elapsed / Self.flightTime, 1)
            view.moveFlyingIcon(flight.layer, from: flight.start, to: flight.end, progress: progress)
            if progress > 0.55 { isOpening = false }
            self.flight = flight
            if progress >= 1 {
                rail.land()
                flight.layer.removeFromSuperlayer()
                self.flight = nil
            }
        }

        let isResting = right.isResting(at: targets.right) && top.isResting(at: targets.top) && bottom.isResting(at: targets.bottom)
        if !isOpening, flight == nil, isSimplified || right.position < button.x + half + 1.5 { return finish() }
        // 展开后停下时钟，关闭或选中时再启动。
        if isOpening, isResting, flight == nil { clock.stop() }
    }
}

/// 绘制连成一体的按钮与面板。
@MainActor
private final class GrowthView: NSView {
    /// 按钮边长的一半，比虚线框略大，正好盖住它。
    static let half: CGFloat = 19
    private static let corner: CGFloat = 16
    private static let fillet: CGFloat = 13

    let palette: Palette
    var onClose: (() -> Void)?
    private(set) var list: AddList?
    private let shape = CAShapeLayer()
    private let glyph = CAShapeLayer()
    /// 列表位置固定，形状还没长到或已经缩回的地方不能露出文字。
    private let listMask = CAShapeLayer()
    private var closeArea = NSRect.zero

    init(frame: NSRect, palette: Palette) {
        self.palette = palette
        super.init(frame: frame)
        wantsLayer = true
        shape.fillColor = palette.popup.cgColor
        shape.shadowColor = NSColor.black.cgColor
        shape.shadowOpacity = palette.isDark ? 0.5 : 0.2
        shape.shadowRadius = 14
        shape.shadowOffset = CGSize(width: 0, height: 6)
        let plus = CGMutablePath()
        plus.addLines(between: [CGPoint(x: -6, y: 0), CGPoint(x: 6, y: 0)])
        plus.addLines(between: [CGPoint(x: 0, y: -6), CGPoint(x: 0, y: 6)])
        glyph.path = plus
        glyph.lineWidth = 1.8
        glyph.lineCap = .round
        glyph.strokeColor = palette.text.withAlphaComponent(0.85).cgColor
        layer?.addSublayer(shape)
        layer?.addSublayer(glyph)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    func install(_ list: AddList, frame: NSRect) {
        self.list = list
        list.frame = frame
        list.wantsLayer = true
        addSubview(list)
        list.layer?.mask = listMask
    }

    func contains(_ point: NSPoint) -> Bool { shape.path?.contains(point) ?? false }

    override func hitTest(_ point: NSPoint) -> NSView? {
        // 本视图铺满窗口，父视图坐标与自身只差上下方向。
        let local = convert(point, from: superview)
        return contains(local) ? super.hitTest(point) : nil
    }

    override func mouseUp(with event: NSEvent) {
        if closeArea.contains(convert(event.locationInWindow, from: nil)) { onClose?() }
    }

    func update(button: CGPoint, join: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat, extent: ClosedRange<CGFloat>) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let path = Self.outline(button: button, join: join, right: right, top: top, bottom: bottom)
        shape.path = path
        shape.shadowPath = path
        shape.contentsScale = window?.backingScaleFactor ?? 2
        closeArea = NSRect(x: button.x - Self.half, y: button.y - Self.half, width: join - button.x + Self.half, height: Self.half * 2)

        let reach = min(max((right - button.x - Self.half) / 110, 0), 1)
        glyph.position = button
        glyph.setAffineTransform(CGAffineTransform(rotationAngle: reach * .pi / 4))
        let opened = (bottom - top - Self.half * 2) / (extent.upperBound - extent.lowerBound - Self.half * 2)
        let visible = min(max((opened - 0.62) / 0.33, 0), 1)
        list?.alphaValue = visible
        let origin = NSPoint(x: join + (1 - visible) * 10, y: extent.lowerBound)
        list?.setFrameOrigin(origin)
        var shift = CGAffineTransform(translationX: -origin.x, y: -origin.y)
        listMask.path = path.copy(using: &shift)
        CATransaction.commit()
    }

    /// 左边是按钮，右边是面板，相接处用反向圆角过渡。
    private static func outline(button: CGPoint, join: CGFloat, right: CGFloat, top: CGFloat, bottom: CGFloat) -> CGPath {
        let left = button.x - half
        let upper = button.y - half
        let lower = button.y + half
        let path = CGMutablePath()
        guard right > join + 20 else {
            path.addRoundedRect(
                in: CGRect(x: left, y: upper, width: max(right - left, half * 2), height: half * 2), cornerWidth: 10, cornerHeight: 10
            )
            return path
        }
        let top = min(top, upper), bottom = max(bottom, lower)
        // 高出按钮的部分不足以放下两个圆角时，按比例缩小。
        func split(_ room: CGFloat) -> (fillet: CGFloat, corner: CGFloat) {
            let scale = min(room / (fillet + corner), 1)
            return (fillet * scale, corner * scale)
        }
        let above = split(upper - top), below = split(bottom - lower)
        let outer = min(corner, (bottom - top) / 2, (right - join) / 2)
        path.move(to: CGPoint(x: left + 10, y: upper))
        path.addLine(to: CGPoint(x: join - above.fillet, y: upper))
        path.addQuadCurve(to: CGPoint(x: join, y: upper - above.fillet), control: CGPoint(x: join, y: upper))
        path.addLine(to: CGPoint(x: join, y: top + above.corner))
        path.addQuadCurve(to: CGPoint(x: join + above.corner, y: top), control: CGPoint(x: join, y: top))
        path.addArc(tangent1End: CGPoint(x: right, y: top), tangent2End: CGPoint(x: right, y: bottom), radius: outer)
        path.addArc(tangent1End: CGPoint(x: right, y: bottom), tangent2End: CGPoint(x: join, y: bottom), radius: outer)
        path.addLine(to: CGPoint(x: join + below.corner, y: bottom))
        path.addQuadCurve(to: CGPoint(x: join, y: bottom - below.corner), control: CGPoint(x: join, y: bottom))
        path.addLine(to: CGPoint(x: join, y: lower + below.fillet))
        path.addQuadCurve(to: CGPoint(x: join - below.fillet, y: lower), control: CGPoint(x: join, y: lower))
        path.addArc(tangent1End: CGPoint(x: left, y: lower), tangent2End: CGPoint(x: left, y: upper), radius: 10)
        path.addArc(tangent1End: CGPoint(x: left, y: upper), tangent2End: CGPoint(x: join, y: upper), radius: 10)
        path.closeSubpath()
        return path
    }

    // MARK: - 飞向侧栏的图标

    func makeFlyingIcon(_ image: NSImage?) -> CALayer {
        let icon = CALayer()
        let scale = (window?.backingScaleFactor ?? 2) * 1.5
        icon.contentsScale = scale
        icon.contents = image?.layerContents(forContentsScale: scale)
        icon.contentsGravity = .resizeAspect
        icon.zPosition = 10
        icon.bounds.size = CGSize(width: AddList.iconSize, height: AddList.iconSize)
        layer?.addSublayer(icon)
        return icon
    }

    func moveFlyingIcon(_ icon: CALayer, from start: CGPoint, to end: CGPoint, progress: CGFloat) {
        let eased = progress * progress * (3 - 2 * progress)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        icon.position = CGPoint(
            x: start.x + (end.x - start.x) * eased,
            y: start.y + (end.y - start.y) * eased - sin(.pi * eased) * 26
        )
        let size = AddList.iconSize + (42 - AddList.iconSize) * eased
        icon.bounds.size = CGSize(width: size, height: size)
        CATransaction.commit()
    }
}

/// 面板里的应用列表。
@MainActor
final class AddList: NSView {
    static let iconSize: CGFloat = 26
    private static let rowHeight: CGFloat = 36
    private static let padding: CGFloat = 8
    private static let footer: CGFloat = 45

    /// 第二个参数是图标在面板视图里的位置。
    var onPick: ((NSRunningApplication, NSRect) -> Void)?
    var onChooseOther: (() -> Void)?
    var isEnabled = true { didSet { rows.forEach { $0.isEnabled = isEnabled } } }
    private let scroll = NSScrollView()
    private let line = NSView()
    private var rows: [AddRow] = []
    private let other: AddRow

    var preferredHeight: CGFloat { Self.padding * 2 + CGFloat(rows.count - 1) * Self.rowHeight + Self.footer }

    init(apps: [NSRunningApplication], palette: Palette) {
        weak var target: AddList?
        other = AddRow(title: "选择其他应用…", icon: nil, palette: palette) { _ in target?.onChooseOther?() }
        super.init(frame: .zero)
        target = self
        let list = FlippedView()
        let appRows = apps.map { app in
            AddRow(title: app.localizedName ?? "", icon: app.icon, palette: palette) { [weak self] row in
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
        let bottom = bounds.height - Self.padding - Self.footer
        line.isHidden = rows.count == 1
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
