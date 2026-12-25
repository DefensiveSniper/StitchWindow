import AppKit
import StitchWindowCore

/// 从侧栏按钮长出的面板里的内容。
@MainActor
protocol GrowthContent: NSView {
    /// 面板开始收回后不再响应点击。
    var isEnabled: Bool { get set }
    var preferredHeight: CGFloat { get }
}

/// 从侧栏按钮向右长出的面板。
///
/// 按钮与面板是同一个形状：先向右伸出，再上下展开；关闭时原路缩回。
@MainActor
class GrowthPanel {
    private static let shadowRoom: CGFloat = 40

    let panel: NSPanel
    let view: GrowthView
    let content: GrowthContent
    private let width: CGFloat
    private let anchor: () -> CGPoint
    private let hostFrame: NSRect
    private let onClose: () -> Void
    private(set) lazy var clock = FrameClock(view: view) { [weak self] in self?.advance(by: $0) }
    private var monitors: [Any] = []
    private(set) var isOpening = true
    private var isClosed = false
    private var right: Spring
    private var top: Spring
    private var bottom: Spring
    /// 完全展开时面板的上下边。
    private let extent: ClosedRange<CGFloat>

    /// `button` 返回按钮中心的屏幕坐标。
    init(
        title: String, host: NSRect, palette: Palette, width: CGFloat, content: GrowthContent, showsPlus: Bool,
        button anchor: @escaping () -> CGPoint, onClose: @escaping () -> Void
    ) {
        self.width = width
        self.content = content
        self.anchor = anchor
        self.onClose = onClose
        hostFrame = host
        let room = Self.shadowRoom
        let frame = NSRect(
            x: host.minX, y: host.minY - room, width: Metrics.railWidth + width + room, height: host.height + room * 2
        )
        view = GrowthView(frame: NSRect(origin: .zero, size: frame.size), palette: palette, showsPlus: showsPlus)
        panel = NSPanel(contentRect: frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.collectionBehavior = [.canJoinAllApplications, .fullScreenNone]
        panel.title = title
        panel.contentView = view

        let button = CGPoint(x: anchor().x - frame.minX, y: frame.maxY - anchor().y)
        let height = min(content.preferredHeight, host.height - 20)
        // 尽量让按钮靠近面板下部，同时不超出底板。
        let lowest = room + host.height - 10 - height
        let highest = room + 10
        let start = max(min(button.y - min(height * 0.8, height - 40), lowest), highest)
        extent = min(start, button.y - 34)...max(start + height, button.y + 34)
        right = Spring(position: button.x + GrowthView.half)
        top = Spring(position: button.y - GrowthView.half)
        bottom = Spring(position: button.y + GrowthView.half)

        view.install(content, frame: NSRect(
            x: Metrics.railWidth - 2, y: extent.lowerBound, width: width, height: extent.upperBound - extent.lowerBound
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
        content.isEnabled = false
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
        willClose()
        panel.orderOut(nil)
        onClose()
    }

    /// 面板消失前的收尾。
    func willClose() {}

    /// 子类在这里推进自己的动画，返回是否还在进行。
    func animate(by time: TimeInterval) -> Bool { false }

    private func advance(by time: TimeInterval) {
        let isAnimating = animate(by: time)
        let isSimplified = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        let anchor = self.anchor()
        let button = CGPoint(x: anchor.x - panel.frame.minX, y: panel.frame.maxY - anchor.y)
        let half = GrowthView.half
        let join = Metrics.railWidth - 2

        // 伸出一段后才上下展开；缩回时先收拢高度。
        let isWide = right.position > join + 36
        let isTall = bottom.position - top.position > 96
        let targets: (right: CGFloat, top: CGFloat, bottom: CGFloat) = isOpening
            ? (join + width, isWide ? extent.lowerBound : button.y - half, isWide ? extent.upperBound : button.y + half)
            : (isTall ? join + width * 0.7 : button.x + half, button.y - half, button.y + half)
        if isSimplified {
            right = Spring(position: isOpening ? join + width : button.x + half)
            top = Spring(position: isOpening ? extent.lowerBound : button.y - half)
            bottom = Spring(position: isOpening ? extent.upperBound : button.y + half)
        } else {
            right.advance(to: targets.right, by: time)
            top.advance(to: targets.top, by: time)
            bottom.advance(to: targets.bottom, by: time)
        }
        view.update(button: button, join: join, right: right.position, top: top.position, bottom: bottom.position, extent: extent)

        let isResting = right.isResting(at: targets.right) && top.isResting(at: targets.top) && bottom.isResting(at: targets.bottom)
        if !isOpening, !isAnimating, isSimplified || right.position < button.x + half + 1.5 { return finish() }
        // 展开后停下时钟，关闭或播放动画时再启动。
        if isOpening, isResting, !isAnimating { clock.stop() }
    }
}

/// 绘制连成一体的按钮与面板。
@MainActor
final class GrowthView: NSView {
    /// 按钮边长的一半，比虚线框略大，正好盖住它。
    static let half: CGFloat = 19
    private static let corner: CGFloat = 16
    private static let fillet: CGFloat = 13

    let palette: Palette
    /// 收回后按钮上是不是加号。不是的话，叉号随展开逐渐出现。
    private let showsPlus: Bool
    var onClose: (() -> Void)?
    private var list: GrowthContent?
    private let shape = CAShapeLayer()
    private let glyph = CAShapeLayer()
    /// 列表位置固定，形状还没长到或已经缩回的地方不能露出文字。
    private let listMask = CAShapeLayer()
    private var closeArea = NSRect.zero

    init(frame: NSRect, palette: Palette, showsPlus: Bool) {
        self.palette = palette
        self.showsPlus = showsPlus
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

    func install(_ list: GrowthContent, frame: NSRect) {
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
        glyph.opacity = showsPlus ? 1 : Float(reach)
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
