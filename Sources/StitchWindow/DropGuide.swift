import AppKit
import StitchWindowCore

/// 拖入窗口时的引导，盖在被拖窗口上方，不接管鼠标。
///
/// 被拖窗口往往会遮住侧栏，因此引导里重新画一份侧栏：指针进入后图标让出位置，松手插在那里。
/// 在侧栏附近停下来时另外翻出一个口袋，不想挑位置就拖进去，排到末尾。
@MainActor
final class DropGuide {
    enum Target: Equatable {
        /// 已在侧栏里的应用没有序号。
        case slot(Int?)
        case pocket
    }

    /// 停留这么久才算到位，快速甩过不会误加。
    private static let dwell: TimeInterval = 0.15
    private static let pocketReach: CGFloat = 230
    /// 在附近停留多久翻出口袋。
    private static let pause: TimeInterval = 0.3

    private let host: NSPanel
    private let source: RailView
    private let rail: RailView
    private let pocket: PocketView
    private let outline = CAShapeLayer()
    private let tag = NameTag()
    private let icon: NSImage
    private let isHosted: Bool
    private let palette: Palette
    private let view = PlateView()
    private lazy var panel = DragPanel(view: view)
    private var candidate: Target?
    private var pausedSince: TimeInterval?
    private var pausedAt = CGPoint.zero
    private var pocketCheck: DispatchWorkItem?
    private(set) var target: Target?
    private var pending: DispatchWorkItem?

    init(controller: StitchController, host: NSPanel, rail source: RailView, app: NSRunningApplication) {
        self.host = host
        self.source = source
        icon = app.icon ?? NSImage()
        isHosted = controller.apps.contains { $0.id == app.bundleIdentifier }
        palette = .current(controller.preferences.theme)
        rail = RailView(controller: controller)
        pocket = PocketView(icon: icon, palette: palette)
        var frame = host.frame
        frame.size.width = Metrics.railWidth + 340
        panel.setFrame(frame, display: false)
        panel.appearance = controller.preferences.theme.appearance
        view.frame = NSRect(origin: .zero, size: frame.size)
        view.wantsLayer = true
        // 侧栏周围露出的底板也要盖住被拖窗口。
        let back = CALayer()
        back.frame = CGRect(x: 0, y: 0, width: Metrics.railWidth, height: frame.height)
        back.backgroundColor = palette.backdrop.cgColor
        back.cornerRadius = Metrics.hostRadius
        back.maskedCorners = [.layerMinXMinYCorner, .layerMinXMaxYCorner]
        view.layer?.addSublayer(back)
        view.addSubview(pocket)
        view.addSubview(rail)
        rail.showsNames = false
        source.showsNames = false
        rail.frame = source.frame
        rail.reload(palette: palette)
        rail.layoutSubtreeIfNeeded()
        rail.matchScroll(of: source)
        pocket.frame = NSRect(x: Metrics.railWidth - 12, y: frame.height / 2 - 110, width: 240, height: 220)

        outline.path = CGPath(roundedRect: rail.frame.insetBy(dx: 3, dy: 3), cornerWidth: 25, cornerHeight: 25, transform: nil)
        outline.fillColor = palette.seam.withAlphaComponent(0.06).cgColor
        outline.strokeColor = palette.seam.cgColor
        outline.lineWidth = 2
        outline.lineCap = .round
        outline.lineDashPattern = [9, 7]
        let run = CABasicAnimation(keyPath: "lineDashPhase")
        run.fromValue = 0
        run.toValue = -16
        run.duration = 0.7
        run.repeatCount = .infinity
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion { outline.add(run, forKey: "run") }
        let top = PlateView(frame: view.bounds)
        top.wantsLayer = true
        top.layer?.addSublayer(outline)
        view.addSubview(top)
        view.alphaValue = 0
    }

    /// `point` 是主屏左上角为原点的坐标。
    func update(_ point: CGPoint) {
        let frame = Screens.toAX(host.frame)
        let local = CGPoint(x: point.x - frame.minX, y: point.y - frame.minY)
        if !panel.isVisible {
            panel.orderFrontRegardless()
            fade(to: 1, duration: 0.14)
            showHint()
        }
        let isOnRail = local.x >= 0 && local.x < Metrics.railWidth
        updatePocket(at: point, isNear: !isOnRail && local.x < Metrics.railWidth + Self.pocketReach)
        // 已在侧栏里的应用保持原来的位置。
        let index = rail.open(at: isOnRail && !isHosted ? local.y - rail.frame.minY : nil, icon: icon)
        if isOnRail { settle(.slot(index)) }
        else if pocket.isOpen, pocket.accepts(view.convert(local, to: pocket)) { settle(.pocket) }
        else { settle(nil) }
    }

    /// 直接拖向侧栏时口袋不出现，在附近停下来才翻出。
    private func updatePocket(at point: CGPoint, isNear: Bool) {
        guard isNear else {
            pausedSince = nil
            pocket.isOpen = false
            return
        }
        guard !pocket.isOpen else { return }
        if pausedSince == nil || hypot(point.x - pausedAt.x, point.y - pausedAt.y) > 14 {
            pausedAt = point
            pausedSince = CACurrentMediaTime()
            // 停住不动时不会再收到拖动事件，到时间后主动检查。
            pocketCheck?.cancel()
            let check = DispatchWorkItem { [weak self] in
                guard let self, self.pausedSince != nil, self.panel.isVisible else { return }
                self.pocket.isOpen = true
                self.showHint()
            }
            pocketCheck = check
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.pause, execute: check)
        }
    }

    /// 换到另一个位置时立即让位，但要停留一会儿才接受松手。同在侧栏内换格不重新计时。
    private func settle(_ next: Target?) {
        let isSameKind: Bool
        switch (candidate, next) {
        case (.slot, .slot), (.pocket, .pocket): isSameKind = true
        default: isSameKind = candidate == next
        }
        guard candidate != next else { return }
        candidate = next
        if isSameKind { if target != nil { target = next }; showHint(); return }
        target = nil
        pending?.cancel()
        pocket.isReady = false
        showHint()
        guard next != nil else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.target = self.candidate
            self.pocket.isReady = self.target == .pocket
            self.showHint()
        }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.dwell, execute: work)
    }

    private func showHint() {
        switch candidate {
        case .slot: if target != nil { tag.show("松开以加入", for: rail.gapAnchor ?? rail.add, palette: palette, in: panel) }
        case .pocket: tag.hide()
        case nil: if pocket.isOpen { tag.hide() } else { tag.show("拖到侧栏加入", for: rail.add, palette: palette, in: panel) }
        }
    }

    /// 离开底板时暂时隐藏，回来后重新出现。
    func hide() {
        guard panel.isVisible else { return }
        rail.open(at: nil, icon: icon)
        settle(nil)
        pausedSince = nil
        pocketCheck?.cancel()
        pocket.isOpen = false
        tag.hide()
        panel.orderOut(nil)
        view.alphaValue = 0
    }

    func finish(after delay: TimeInterval = 0) {
        source.showsNames = true
        if target != nil { source.matchScroll(of: rail) }
        pending?.cancel()
        pocketCheck?.cancel()
        pausedSince = nil
        tag.hide()
        pocket.isOpen = false
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [self] in
            fade(to: 0, duration: 0.12)
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.14) { [panel, rail, tag, icon] in
                rail.open(at: nil, icon: icon)
                tag.close()
                panel.orderOut(nil)
            }
        }
    }

    private func fade(to alpha: CGFloat, duration: TimeInterval) {
        NSAnimationContext.runAnimationGroup {
            $0.duration = duration
            view.animator().alphaValue = alpha
        }
    }
}

/// 从侧栏右侧翻出的口袋。
@MainActor
final class PocketView: PlateView {
    private static let size = CGSize(width: 156, height: 184)
    var isOpen = false { didSet { if isOpen != oldValue { clock.start() } } }
    var isReady = false { didSet { if isReady != oldValue { clock.start() } } }
    private let shape = CAShapeLayer()
    private let edge = CAShapeLayer()
    private let seams = CAShapeLayer()
    private let picture = CALayer()
    private let label = NSTextField(labelWithString: "")
    private let palette: Palette
    private var open = Spring(position: 0)
    private var ready = Spring(position: 0)
    private lazy var clock = FrameClock(view: self) { [weak self] in self?.advance(by: $0) }

    init(icon: NSImage, palette: Palette) {
        self.palette = palette
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        shape.fillColor = palette.popup.cgColor
        shape.shadowColor = NSColor.black.cgColor
        shape.shadowOpacity = palette.isDark ? 0.45 : 0.18
        shape.shadowRadius = 12
        shape.shadowOffset = CGSize(width: 0, height: 5)
        edge.strokeColor = palette.seam.cgColor
        edge.lineWidth = 2
        edge.lineCap = .round
        edge.lineDashPattern = [9, 7]
        seams.strokeColor = palette.seam.cgColor
        seams.lineWidth = 2.4
        seams.lineCap = .round
        picture.contentsScale = 3
        picture.contents = icon.layerContents(forContentsScale: 3)
        picture.contentsGravity = .resizeAspect
        [shape, edge, seams, picture].forEach { layer?.addSublayer($0) }
        label.font = .systemFont(ofSize: 13, weight: .semibold)
        label.textColor = palette.text
        label.alignment = .center
        addSubview(label)
        draw()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func accepts(_ point: CGPoint) -> Bool {
        CGRect(x: 0, y: (bounds.height - Self.size.height) / 2, width: Self.size.width + 14, height: Self.size.height).contains(point)
    }

    private func advance(by time: TimeInterval) {
        open.advance(to: isOpen ? 1 : 0, by: time * 1.5)
        ready.advance(to: isReady ? 1 : 0, by: time * 1.5)
        draw()
        if abs(open.position - (isOpen ? 1 : 0)) < 0.003, abs(open.velocity) < 0.03,
           abs(ready.position - (isReady ? 1 : 0)) < 0.003, abs(ready.velocity) < 0.03 { clock.stop() }
    }

    private func draw() {
        let amount = max(open.position, 0), lift = max(ready.position, 0)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let width = Self.size.width * amount, height = Self.size.height * (0.72 + 0.28 * amount)
        let rect = CGRect(x: 0, y: (bounds.height - height) / 2, width: width + 4, height: height).insetBy(dx: 0, dy: -4 * lift)
        layer?.opacity = Float(min(amount * 3, 1))
        shape.path = CGPath(roundedRect: rect, cornerWidth: min(16, rect.width / 2), cornerHeight: 16, transform: nil)
        let inner = rect.insetBy(dx: 9, dy: 9).offsetBy(dx: 4, dy: 0)
        let isRoomy = inner.width > 24
        edge.isHidden = !isRoomy
        edge.path = isRoomy ? CGPath(roundedRect: inner, cornerWidth: 10, cornerHeight: 10, transform: nil) : nil
        edge.fillColor = palette.seam.withAlphaComponent(0.05 + 0.11 * min(lift, 1)).cgColor
        let thread = CGMutablePath()
        for index in 0..<5 {
            let y = rect.minY + 24 + CGFloat(index) * (rect.height - 46) / 4
            thread.move(to: CGPoint(x: 1, y: y + 2))
            thread.addLine(to: CGPoint(x: 16, y: y - 2))
        }
        seams.path = thread
        seams.strokeEnd = min(amount, 1)
        let side = 42 + 10 * lift
        picture.frame = CGRect(x: rect.midX + 3 - side / 2, y: rect.midY - 16 - side / 2, width: side, height: side)
        picture.opacity = Float(max(0, amount * 2 - 1) * (0.6 + 0.4 * min(lift, 1)))
        CATransaction.commit()
        label.stringValue = isReady ? "松开以加入" : "拖到这里加入"
        label.alphaValue = max(0, amount * 2 - 1)
        label.frame = NSRect(x: rect.midX - 57, y: rect.midY + 24, width: 120, height: 18)
    }
}
