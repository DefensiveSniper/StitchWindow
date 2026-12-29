import AppKit
import StitchWindowCore

/// 底板窗口：左侧是侧栏，其余部分被应用窗口盖住。
final class HostPanel: NSPanel {
    /// 侧栏只用鼠标操作，键盘输入始终留给被拼接的应用。
    override var canBecomeKey: Bool { false }
    /// 右键不经过视图的延迟排序，底板会先跑到应用窗口上方，需要立刻排回去。
    var onRightMouseDown: (() -> Void)?
    /// 底板当前是否垫在应用窗口下面。欢迎页是独立窗口，不需要排序。
    var isBacking: () -> Bool = { false }
    /// 按下和松开侧栏或缝时，把底板排回应用窗口正下方。
    var onPress: (() -> Void)?
    private var isPressing = false
    /// 该位置是不是同台的缝。
    var isSeam: (NSPoint) -> Bool = { _ in false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .rightMouseDown || (event.type == .leftMouseDown && event.modifierFlags.contains(.control)) {
            NSApp.preventWindowOrdering()
            onRightMouseDown?()
        } else if event.type == .leftMouseDown, isBacking(),
                  contentView?.hitTest(event.locationInWindow) is RailCell || isSeam(event.locationInWindow) {
            isPressing = true
            settle()
        } else if event.type == .leftMouseUp, isPressing {
            isPressing = false
            settle()
        }
        super.sendEvent(event)
    }

    /// 系统会在按下或松开后把底板提到最前，前后各排一次。不能降低窗口层级，否则台前调度的缩略图会浮到侧栏上面。
    private func settle() {
        onPress?()
        DispatchQueue.main.async { [weak self] in self?.onPress?() }
    }

    /// 拼接时允许随应用移出屏幕，不让系统把底板拉回来。
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

@MainActor
final class HostPanelController {
    let panel: HostPanel
    private let controller: StitchController
    private let plate: BackplateView
    let rail: RailView
    private let welcome: WelcomeView
    private var growth: GrowthPanel?
    private var serverOrigin: CGPoint?
    /// 首次显示欢迎页的位置，默认在屏幕中央。
    var startOrigin: CGPoint?

    init(controller: StitchController, actions: RailViewDelegate) {
        self.controller = controller
        rail = RailView(controller: controller)
        rail.delegate = actions
        welcome = WelcomeView(controller: controller, showApps: { [weak actions] in actions?.railShowApps() })
        plate = BackplateView(controller: controller)
        panel = HostPanel(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.title = "StitchWindow"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isFloatingPanel = false
        panel.level = .normal
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        // 台前调度按应用分组；允许加入其他应用的分组，底板才能和应用同时显示。
        panel.collectionBehavior = [.canJoinAllApplications, .fullScreenNone]
        panel.contentView = plate
        panel.onRightMouseDown = { [weak controller] in controller?.reorderNow() }
        panel.isBacking = { [weak controller] in controller?.mode == .stitched }
        panel.onPress = { [weak controller] in controller?.reorderNow() }
        panel.isSeam = { [weak plate] in plate?.seam(at: $0) != nil }
        plate.onSeamHover = { [weak self] in self?.updateOpening() }
        rail.onHoverChange = { [weak self] in self?.updateOpening() }
        plate.addSubview(rail)
        plate.addSubview(welcome)
    }

    func reload() {
        let palette = Palette.current(controller.preferences.theme)
        panel.appearance = controller.preferences.theme.appearance
        plate.palette = palette
        rail.reload(palette: palette)
        welcome.reload(palette: palette)
        syncSeams()
        layout()
    }

    /// 从新增按钮长出应用列表。`chooseOther` 在用户要选择未运行的应用时调用。
    func showAddPanel(chooseOther: @escaping () -> Void) {
        rail.revealAddButton()
        present(from: rail.add) { [rail, controller, panel] onClose in
            AddPanel(
                host: panel.frame, choices: AddPanel.candidates(excluding: controller.apps.map(\.id)), palette: .current(controller.preferences.theme),
                rail: AddPanel.Rail(
                    button: { rail.center(of: rail.add) },
                    insert: { rail.insert($0, url: $1) },
                    land: { rail.land() }
                ),
                onChooseOther: chooseOther, onClose: onClose
            )
        }
    }

    /// 从更新按钮长出新版本的说明。
    func showUpdate() {
        guard case .available(let release) = controller.updates.state else { return }
        present(from: rail.update) { [rail, controller, panel] onClose in
            let palette = Palette.current(controller.preferences.theme)
            let card = UpdateCard(release: release, problem: controller.updates.problem, palette: palette)
            let opened = GrowthPanel(
                title: "更新", host: panel.frame, palette: palette, width: UpdateCard.width, content: card, showsPlus: false,
                button: { rail.center(of: rail.update) }, onClose: onClose
            )
            card.onLater = { [weak opened] in opened?.close() }
            card.onInstall = { [weak opened] in
                opened?.close()
                controller.updates.install()
            }
            return opened
        }
    }

    private func present(from cell: RailCell, make: (_ onClose: @escaping () -> Void) -> GrowthPanel) {
        guard growth == nil, panel.isVisible, !controller.isGrouping else { return }
        rail.nameTag.hide()
        let opened = make { [weak self] in
            self?.rail.setHidden(false, cell)
            self?.growth = nil
            self?.controller.onEscape = nil
        }
        growth = opened
        controller.onEscape = { [weak opened] in opened?.close() }
        opened.open()
        rail.setHidden(true, cell)
    }

    /// 按下侧栏时，系统会先把底板提到应用窗口前面，下一帧才能排回去。
    /// 指针在侧栏上时，先把被应用盖住的部分挖空，这一帧就看不出来。
    private func updateOpening() {
        let isNeeded = (rail.isHovering || plate.hoveredSeam != nil) && !controller.isResizing && controller.mode == .stitched
        let covered = controller.isFocusing ? localPanes : [welcome.frame]
        plate.openings = isNeeded ? covered.map { $0.insetBy(dx: 2, dy: 2) } : []
    }

    /// 底板内的坐标只取决于排列，与底板在屏幕上的位置无关。
    private func local(_ rect: CGRect) -> CGRect {
        guard let area = controller.clientFrame else { return rect }
        return rect.offsetBy(dx: Metrics.railWidth - area.minX, dy: Metrics.margin - area.minY)
    }

    private func syncSeams() { plate.seams = controller.focusSeams.mapValues(local) }

    private var localPanes: [CGRect] { controller.paneFrames.values.map(local) }

    /// 坐标从主屏左上角起算。平移时直接更新底板，调整大小时交给 AppKit 重新布局。
    func apply(mode: HostMode, frame: CGRect?, dragging: Bool) {
        if mode == .stitched, dragging, let frame, panel.isVisible, frame.size == panel.frame.size,
           WindowMotion.moveHost(panel, to: frame.origin) {
            if serverOrigin == nil {
                growth?.hostChanged(to: nil)
                rail.nameTag.hostChanged(to: nil)
            }
            serverOrigin = frame.origin
            return
        }
        welcome.isHidden = mode != .standalone
        defer {
            serverOrigin = nil
            growth?.hostChanged(to: panel.isVisible ? panel.frame : nil)
            rail.nameTag.hostChanged(to: panel.isVisible ? panel.frame : nil)
            syncSeams()
            updateOpening()
        }
        switch mode {
        case .hidden:
            panel.orderOut(nil)
        case .stitched:
            guard let target = frame else { return }
            let frame = Screens.toAppKit(target)
            // 拖回起点或切换到同位置的窗口时，AppKit 的缓存可能与目标相同，仍需复位底板。
            if let serverOrigin, serverOrigin != target.origin, panel.frame == frame {
                _ = WindowMotion.moveHost(panel, to: target.origin)
            }
            if panel.frame != frame {
                let isResized = panel.frame.size != frame.size
                panel.setFrame(frame, display: false)
                if isResized {
                    layout()
                    plate.needsDisplay = true
                }
            }
        case .standalone:
            let size = NSSize(
                width: Metrics.railWidth + Metrics.standaloneContentSize.width,
                height: Metrics.standaloneContentSize.height
            )
            let visible = (panel.screen ?? NSScreen.main)?.visibleFrame ?? .zero
            let origin = panel.isVisible
                ? NSPoint(x: panel.frame.minX, y: panel.frame.maxY - size.height)
                : startOrigin ?? NSPoint(x: visible.midX - size.width / 2, y: visible.midY - size.height / 2)
            startOrigin = nil
            panel.setFrame(NSRect(origin: origin, size: size), display: true)
            layout()
            panel.orderFrontRegardless()
        }
    }

    /// 台前调度管理分组，调度中心只展示当前应用。独立的欢迎页保留自己的预览。
    func setGrouped(_ grouped: Bool) {
        var behavior: NSWindow.CollectionBehavior = [.fullScreenNone]
        if !grouped { behavior.insert(.canJoinAllApplications) }
        if controller.mode == .stitched { behavior.insert(.transient) }
        if panel.collectionBehavior != behavior { panel.collectionBehavior = behavior }
    }

    func order(below windowNumber: Int) {
        // 应用可能在另一个桌面空间：先移出再排序，底板才会出现在当前空间。
        if panel.isVisible, !panel.isOnActiveSpace { panel.orderOut(nil) }
        panel.order(.below, relativeTo: windowNumber)
    }

    private func layout() {
        let margin = Metrics.margin
        let railWidth = Metrics.railWidth
        let size = plate.bounds.size
        rail.frame = NSRect(x: margin, y: margin, width: railWidth - margin * 2, height: size.height - margin * 2)
        welcome.frame = NSRect(x: railWidth, y: margin, width: size.width - railWidth - margin, height: size.height - margin * 2)
        rail.needsLayout = true
        welcome.needsLayout = true
    }
}

/// 底板背景。拖动空白处可连同应用一起移动。
final class BackplateView: PlateView {
    var palette = Palette.light { didSet { needsDisplay = true } }
    private let controller: StitchController
    private var grabOffset: NSPoint?

    init(controller: StitchController) {
        self.controller = controller
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 挖空的区域，透过它能看到后面的窗口。
    var openings: [NSRect] = [] { didSet { if openings != oldValue { updateMask() } } }

    // MARK: - 同台的缝

    var seams: [FocusLayout.Seam: CGRect] = [:] {
        didSet {
            guard seams != oldValue else { return }
            if let hoveredSeam, seams[hoveredSeam] == nil { self.hoveredSeam = nil }
            needsDisplay = true
        }
    }
    private(set) var hoveredSeam: FocusLayout.Seam? {
        didSet {
            guard hoveredSeam != oldValue else { return }
            needsDisplay = true
            onSeamHover?()
        }
    }
    var onSeamHover: (() -> Void)?
    private var hoverArea: NSTrackingArea?

    func seam(at point: NSPoint) -> FocusLayout.Seam? {
        let point = convert(point, from: nil)
        return seams.first { $0.value.contains(point) }?.key
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseMoved, .mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseMoved(with event: NSEvent) {
        guard !seams.isEmpty else { return }
        hoveredSeam = seam(at: event.locationInWindow)
        guard let hoveredSeam else { return NSCursor.arrow.set() }
        (hoveredSeam == .split ? NSCursor.resizeLeftRight : .resizeUpDown).set()
    }

    override func mouseExited(with event: NSEvent) {
        guard hoveredSeam != nil else { return }
        hoveredSeam = nil
        NSCursor.arrow.set()
    }

    private func drawSeams() {
        guard let context = NSGraphicsContext.current?.cgContext else { return }
        context.setLineCap(.round)
        for (seam, rect) in seams {
            let isHovered = seam == hoveredSeam
            context.addPath(SeamShape.stitches(in: rect, isVertical: seam == .split, reach: isHovered ? 4.5 : 3.6, isFlipped: true))
            context.setLineWidth(isHovered ? 3 : 2.2)
            context.setStrokeColor(palette.seam.withAlphaComponent(isHovered ? 1 : 0.75).cgColor)
            context.strokePath()
        }
    }


    private func updateMask() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if openings.isEmpty {
            layer?.mask = nil
        } else {
            let path = CGMutablePath()
            path.addRect(bounds)
            for rect in openings { path.addRoundedRect(in: rect, cornerWidth: min(14, rect.width / 2), cornerHeight: min(14, rect.height / 2)) }
            let mask = CAShapeLayer()
            mask.path = path
            mask.fillRule = .evenOdd
            layer?.mask = mask
        }
        CATransaction.commit()
    }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: Metrics.hostRadius, yRadius: Metrics.hostRadius)
        palette.backdrop.setFill()
        path.fill()
        drawSeams()
    }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        // 缝的拖动由鼠标监听接管，走到这里说明监听没有生效，不能当成移动窗口。
        if seam(at: event.locationInWindow) != nil { return }
        // 以按下事件的抓取点为准，主线程忙时指针可能已经移开。
        grabOffset = event.locationInWindow
        controller.beginHostDrag()
    }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let grabOffset else { return }
        openings = []
        let mouse = NSEvent.mouseLocation
        let origin = NSPoint(x: mouse.x - grabOffset.x, y: mouse.y - grabOffset.y)
        if controller.mode == .stitched {
            controller.dragHost(toAppKit: NSRect(origin: origin, size: window.frame.size))
        } else {
            window.setFrameOrigin(origin)
        }
    }

    override func mouseUp(with event: NSEvent) {
        grabOffset = nil
        controller.endHostDrag()
    }
}

/// 没有可拼接窗口时的引导内容。
final class WelcomeView: PlateView {
    private let controller: StitchController
    private let showApps: () -> Void
    private let icon = NSImageView()
    private let heading = NSTextField(labelWithString: "")
    private let detail = NSTextField(wrappingLabelWithString: "")
    private let button = NSButton()
    private let stack = NSStackView()

    init(controller: StitchController, showApps: @escaping () -> Void) {
        self.controller = controller
        self.showApps = showApps
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        heading.font = .systemFont(ofSize: 18, weight: .semibold)
        detail.font = .systemFont(ofSize: 13)
        detail.alignment = .center
        detail.preferredMaxLayoutWidth = 340
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.target = self
        button.action = #selector(primaryAction)
        stack.orientation = .vertical
        stack.spacing = 14
        [icon, heading, detail, button].forEach(stack.addArrangedSubview)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            detail.widthAnchor.constraint(lessThanOrEqualToConstant: 340)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }
    override func mouseDragged(with event: NSEvent) { superview?.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { superview?.mouseUp(with: event) }

    func reload(palette: Palette) {
        layer?.backgroundColor = palette.surface.cgColor
        heading.textColor = palette.text
        detail.textColor = palette.secondaryText
        let symbol: String
        button.isHidden = controller.isGrouping
        if controller.isGrouping {
            symbol = "squares.leading.rectangle"
            heading.stringValue = "正在整理窗口"
            detail.stringValue = "正在更新台前调度分组。"
        } else if !controller.isTrusted {
            symbol = "hand.raised"
            heading.stringValue = "需要辅助功能权限"
            detail.stringValue = "StitchWindow 用它移动和切换你加入的应用窗口。不读取窗口里的内容，也不需要屏幕录制权限。授权后会自动继续。"
            button.title = "打开系统设置"
        } else {
            symbol = "macwindow.on.rectangle"
            heading.stringValue = "把常用的应用放进一个窗口"
            detail.stringValue = "加入的应用会显示在左侧栏，点一下就切换，窗口位置和大小保持不变。应用本身不受影响，Dock 图标也照常使用。"
            button.title = "添加应用"
        }
        icon.image = .symbol(symbol, size: 34, color: palette.accent)
    }

    @objc private func primaryAction() {
        guard !controller.isTrusted else { return showApps() }
        AX.openTrustSettings()
    }
}
