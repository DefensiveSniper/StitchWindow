import AppKit
import StitchWindowCore

/// 开场引导，首次打开时出现，也可以从设置里重看：用假的应用窗口走一遍常用操作，不需要任何权限。
///
/// 侧栏、添加面板和拖入引导都是应用里真实的那一套，只有应用窗口是画出来的。
/// 每一步由操作的结果判断是否完成，不限制先后，提示始终指向第一件没做的事。
@MainActor
final class PracticeController: NSObject {
    enum Step: Int, CaseIterable { case add, drop, change, sort, detach }
    private enum Phase { case intro, steps, sewn, finished }

    private(set) var apps: [HostedApp] = []
    private(set) var activeID: String?
    private(set) var preferences: Preferences
    /// 练习中不显示更新按钮，这一份从不检查。
    let updates = UpdateChecker(onChange: {})
    /// 结束页按钮的文字和操作。
    private let ending: (title: String, action: () -> Void)

    private var phase = Phase.intro
    private var done: Set<Step> = []
    private var sewn: Set<Step> = []
    private var isSkipping = false
    private var loose: [PracticeWindow] = []
    private var moving: PracticeWindow?
    private var guide: DropGuide?
    private var growth: AddPanel?
    private var run = 0

    let panel: NSPanel
    private let plate = PracticePlate()
    private let page = PracticePage()
    private let seams = PracticeSeam(count: Step.allCases.count)
    private lazy var rail = RailView(controller: self)
    private let tag = NameTag()
    private let windowHint = WindowHint()
    private let pulse = PulseLayer()
    private var skip: PillButton?
    private var gather: GatherView?
    private var palette: Palette { .current(preferences.theme) }

    /// 重看时真实的底板还在，练习窗口用更高的层级，不会被它盖住。
    init(preferences: Preferences, isReplay: Bool, ending: (title: String, action: () -> Void)) {
        self.preferences = preferences
        self.ending = ending
        level = isReplay ? NSWindow.Level(rawValue: NSWindow.Level.normal.rawValue + 1) : .normal
        let size = NSSize(width: Metrics.railWidth + Metrics.standaloneContentSize.width, height: Metrics.standaloneContentSize.height)
        panel = PracticePanel(contentRect: NSRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        super.init()
        panel.title = "StitchWindow"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = true
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.level = level
        panel.appearance = preferences.theme.appearance
        panel.collectionBehavior = [.canJoinAllApplications, .fullScreenNone]
        panel.contentView = plate
        rail.delegate = self
        rail.onDragChange = { [weak self] in self?.showHint() }
        plate.onMove = { [weak self] isMoving in
            guard let self else { return }
            self.isMovingHost = isMoving
            if isMoving { self.growth?.hostChanged(to: nil) }
            self.showHint()
        }
        [rail, page, seams].forEach(plate.addSubview)
        layout()
    }

    private let level: NSWindow.Level
    private var isMovingHost = false

    private func layout() {
        let margin = Metrics.margin, size = plate.bounds.size
        rail.frame = NSRect(x: margin, y: margin, width: Metrics.railWidth - margin * 2, height: size.height - margin * 2)
        page.frame = NSRect(x: Metrics.railWidth, y: margin, width: size.width - Metrics.railWidth - margin, height: size.height - margin * 2)
        seams.frame = NSRect(x: Metrics.railWidth - 16, y: size.height - 210, width: 24, height: 130)
    }

    // MARK: - 开始与结束

    /// 从头开始，不沿用上一次的任何状态。
    func start() {
        run += 1
        phase = .intro
        done = []
        sewn = []
        apps = []
        activeID = nil
        growth?.close()
        guide?.finish()
        guide = nil
        moving = nil
        loose.forEach { $0.vanish() }
        loose = []
        let visible = (NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        // 与右侧的练习窗口一起居中。
        let width = panel.frame.width + Self.space + PracticeWindow.size.width
        panel.setFrameOrigin(CGPoint(
            x: max(visible.midX - width / 2, visible.minX + 12).rounded(), y: (visible.midY - panel.frame.height / 2).rounded()
        ))
        reload()
        gatherWindows()
    }

    private static let space: CGFloat = 36

    /// 散开的窗口收拢成一个，再露出底板。
    private func gatherWindows() {
        gather?.finish()
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            panel.alphaValue = 1
            panel.orderFrontRegardless()
            return
        }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        let current = run
        let gather = GatherView(around: panel.frame, palette: palette)
        self.gather = gather
        gather.play { [weak self] in
            guard let self, self.run == current else { return }
            NSAnimationContext.runAnimationGroup {
                $0.duration = 0.3
                self.panel.animator().alphaValue = 1
            }
        }
    }

    private func begin() {
        phase = .steps
        loose = [makeWindow(.music, at: home)]
        reload(fading: true)
        loose.forEach { $0.appear() }
    }

    private func finish() {
        guard phase != .finished else { return }
        phase = .finished
        loose.forEach { $0.vanish() }
        loose = []
        apps = []
        activeID = nil
        reload(fading: true)
    }

    private func complete(_ step: Step) {
        guard phase == .steps, !done.contains(step) else { return showHint() }
        done.insert(step)
        if !isSkipping { sewn.insert(step) }
        seams.show(Set(sewn.map(\.rawValue)), palette: palette)
        if done.count == Step.allCases.count {
            phase = .sewn
            skip?.isHidden = true
            if sewn.count == done.count { seams.celebrate() }
            leave(after: 2.2, run: run)
        }
        showHint()
    }

    /// 留一会儿看清并排的效果。还按着鼠标时等松开。
    private func leave(after delay: TimeInterval, run current: Int) {
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, self.run == current, self.phase == .sewn else { return }
            if NSEvent.pressedMouseButtons != 0 || self.growth != nil { return self.leave(after: 0.4, run: current) }
            self.finish()
        }
    }

    // MARK: - 显示

    func reload(fading: Bool = false) {
        let palette = palette
        plate.palette = palette
        // 提示占用名称标签的位置，练习中不显示名称。
        rail.showsNames = false
        rail.reload(palette: palette)
        seams.isHidden = phase == .intro
        seams.show(Set(sewn.map(\.rawValue)), palette: palette)
        let content: PracticePage.Content
        switch phase {
        case .intro:
            content = .message(
                "先练练手", "用几个练习窗口试一遍，不会动到你的应用",
                [("开始练习", { [weak self] in self?.begin() }), ("跳过", { [weak self] in self?.finish() })]
            )
        case .steps, .sewn:
            content = activeID.flatMap(PracticeApp.init(rawValue:)).map { .app($0) } ?? .empty("加入的窗口会出现在这里")
        case .finished:
            content = .message(
                sewn.count == Step.allCases.count ? "学会了" : "可以开始了",
                "接下来换成你自己的应用\n拖入和拖出需要开启台前调度",
                [ending]
            )
        }
        page.show(content, palette: palette, fading: fading)
        skip?.removeFromSuperview()
        skip = nil
        if phase == .steps {
            let button = PillButton("跳过这一步", style: .plain, palette: palette) { [weak self] in self?.skipStep() }
            let size = button.intrinsicContentSize
            button.frame = NSRect(x: page.frame.maxX - size.width - 12, y: page.frame.maxY - size.height - 12, width: size.width, height: size.height)
            plate.addSubview(button)
            skip = button
        }
        showHint()
    }

    /// 主题或系统外观变化后重画。其他设置与练习无关。
    func update(_ next: Preferences) {
        preferences = next
        guard palette.isDark != plate.palette.isDark else { return }
        for window in [panel] + loose { window.appearance = next.theme.appearance }
        loose.forEach { $0.show(palette) }
        reload()
    }

    /// 收起全部窗口。之后不再使用。
    func close() {
        run += 1
        phase = .finished
        gather?.finish()
        growth?.hostChanged(to: nil)
        guide?.finish()
        loose.forEach { $0.orderOut(nil) }
        loose = []
        tag.close()
        windowHint.hide()
        pulse.attach(to: nil, palette: palette)
        panel.orderOut(nil)
    }

    func screensChanged() {
        guard let visible = (panel.screen ?? NSScreen.main)?.visibleFrame else { return }
        for window in [panel] + loose { window.setFrameOrigin(window.frame.moved(into: visible).origin) }
        growth?.hostChanged(to: nil)
        showHint()
    }

    func showWindow() {
        guard phase != .intro || panel.alphaValue > 0 else { return }
        panel.orderFrontRegardless()
        loose.forEach { $0.orderFrontRegardless() }
        showHint()
    }

    // MARK: - 提示

    func showHint() {
        tag.hostChanged(to: panel.frame)
        guard phase == .steps, NSApp.isActive, growth == nil, guide == nil, moving == nil, !rail.isDragging, !isMovingHost,
              let step = Step.allCases.first(where: { !done.contains($0) }) else {
            tag.hide()
            windowHint.hide()
            pulse.attach(to: nil, palette: palette)
            return
        }
        let idle = apps.first { $0.id != activeID }
        switch step {
        case .add: point(at: rail.add, "点「+」，加入\(choices.first?.name ?? "应用")")
        case .drop: point(at: loose.first, "拖住标题栏，放到侧栏上")
        case _ where apps.count < 2:
            // 中途把应用拖了出去，先请回来再继续。
            if loose.isEmpty { point(at: rail.add, "点「+」，再加入一个") } else { point(at: loose.last, "拖回侧栏，继续") }
        case .change: point(at: idle.flatMap { rail.cell(for: $0.id) }, "点一下，原地切换")
        case .sort: point(at: apps.last.flatMap { rail.cell(for: $0.id) }, "上下拖动，换个顺序")
        case .detach: point(at: idle.flatMap { rail.cell(for: $0.id) }, "拖到桌面，并排看")
        }
    }

    private func point(at cell: RailCell?, _ text: String) {
        windowHint.hide()
        guard let cell else { return tag.hide() }
        tag.show(text, for: cell, palette: palette)
        pulse.attach(to: cell, palette: palette)
    }

    private func point(at window: PracticeWindow?, _ text: String) {
        tag.hide()
        pulse.attach(to: nil, palette: palette)
        guard let window else { return windowHint.hide() }
        windowHint.show(text, for: window, palette: palette)
    }

    // MARK: - 练习窗口

    /// 底板右侧，放不下时靠屏幕边缘。
    private var home: CGPoint {
        let size = PracticeWindow.size
        let frame = CGRect(x: panel.frame.maxX + Self.space, y: panel.frame.maxY - 60 - size.height, width: size.width, height: size.height)
        return (panel.screen ?? NSScreen.main).map { frame.moved(into: $0.visibleFrame).origin } ?? frame.origin
    }

    private func makeWindow(_ app: PracticeApp, at origin: CGPoint) -> PracticeWindow {
        let window = PracticeWindow(app: app, palette: palette, origin: origin)
        window.level = level
        window.appearance = preferences.theme.appearance
        window.onDrag = { [weak self] in self?.dragged($0, to: $1) }
        window.onDrop = { [weak self] in self?.dropped($0, at: $1) }
        return window
    }

    private func dragged(_ window: PracticeWindow, to mouse: CGPoint) {
        if moving == nil {
            moving = window
            showHint()
        }
        guard panel.frame.contains(mouse) else {
            guide?.hide()
            return
        }
        if guide == nil { guide = DropGuide(controller: self, host: panel, rail: rail, id: window.app.rawValue, icon: window.app.icon) }
        guide?.update(Screens.toAX(CGRect(origin: mouse, size: .zero)).origin)
    }

    private func dropped(_ window: PracticeWindow, at mouse: CGPoint) {
        let target = panel.frame.contains(mouse) ? guide?.target : nil
        guide?.finish(after: target == nil ? 0 : 0.2)
        guide = nil
        moving = nil
        rail.showsNames = false
        guard let target else { return showHint() }
        var index: Int?
        if case .slot(let place) = target { index = place }
        stitch(window, at: index)
        complete(.drop)
    }

    private func stitch(_ window: PracticeWindow, at index: Int? = nil) {
        loose.removeAll { $0 === window }
        window.vanish()
        insert(window.app, at: index)
        activeID = window.app.rawValue
        reload()
    }

    private func insert(_ app: PracticeApp, at index: Int? = nil) {
        guard !apps.contains(where: { $0.id == app.rawValue }) else { return }
        // 有进程号的应用才按运行中显示。
        let entry = HostedAppEntry(bundleID: app.rawValue, path: app.url.path)
        apps.insert(HostedApp(entry: entry, name: app.title, pid: getpid()), at: min(max(index ?? apps.count, 0), apps.count))
    }

    /// 放到桌面，成为单独的窗口。
    private func release(_ id: String, at origin: CGPoint) {
        guard let app = PracticeApp(rawValue: id), apps.contains(where: { $0.id == id }) else { return }
        apps.removeAll { $0.id == id }
        if activeID == id { activeID = apps.first?.id }
        let window = makeWindow(app, at: origin)
        loose.append(window)
        reload()
        window.appear()
        showHint()
    }

    // MARK: - 跳过

    /// 替用户做完这一步，后面的步骤才有东西可用。这一针留空。
    private func skipStep() {
        guard phase == .steps, growth == nil, moving == nil, let step = Step.allCases.first(where: { !done.contains($0) }) else { return }
        isSkipping = true
        defer { isSkipping = false }
        if step.rawValue > Step.drop.rawValue {
            while apps.count < 2 {
                if let window = loose.last { stitch(window) }
                else if let choice = choices.first { add(choice.url, opening: true) }
                else { break }
            }
        }
        let idle = apps.first { $0.id != activeID }?.id
        switch step {
        case .add: if let choice = choices.first { add(choice.url, opening: true) }
        case .drop: if let window = loose.first { stitch(window) }
        case .change: if let idle { activate(idle) }
        case .sort: if let last = apps.last { move(last.id, to: 0) }
        case .detach: if let idle { release(idle, at: home) }
        }
        complete(step)
    }

    private var choices: [AddChoice] {
        PracticeApp.allCases
            .filter { app in !apps.contains { $0.id == app.rawValue } && !loose.contains { $0.app == app } }
            .map { AddChoice(id: $0.rawValue, name: $0.title, icon: $0.icon, url: $0.url) }
    }
}

extension PracticeController: RailSource {
    var isGrouping: Bool { false }
    /// 练习不涉及系统的窗口列表。
    var stageEnabled: Bool { false }
    func reorderNow() {}
    /// 练习里还没有同台。
    var focus: FocusLayout? { nil }
    var isFocusing: Bool { false }
    func dragPlace(for id: String, at point: CGPoint) -> DragPlace { panel.frame.contains(point) ? .stay : .desktop }
    func placeOnStage(_ id: String, at point: CGPoint) {}
    func removePane(_ id: String) {}
    func toggleFocus() {}

    func icon(for app: HostedApp) -> NSImage { PracticeApp(rawValue: app.id)?.icon ?? NSImage() }

    func add(_ url: URL, opening: Bool) {
        guard let app = PracticeApp(rawValue: url.lastPathComponent) else { return }
        insert(app)
        if opening { activeID = app.rawValue }
        reload()
        if opening { complete(.add) }
    }

    func activate(_ id: String) {
        guard id != activeID else { return }
        activeID = id
        reload()
        complete(.change)
    }

    func move(_ id: String, to index: Int) {
        apps.move(id: id, to: index)
        reload()
        complete(.sort)
    }

    func remove(_ id: String) { release(id, at: home) }

    func releaseToDesktop(_ id: String, at point: CGPoint) {
        let visible = (NSScreen.screens.first { $0.frame.contains(point) } ?? NSScreen.main)?.visibleFrame ?? .zero
        let size = PracticeWindow.size
        let drop = Screens.toAX(CGRect(origin: point, size: .zero)).origin
        let origin = WindowDrag.desktopOrigin(at: drop, size: size, visible: Screens.toAX(visible))
        release(id, at: Screens.toAppKit(CGRect(origin: origin, size: size)).origin)
        complete(.detach)
    }
}

extension PracticeController: RailViewDelegate {
    func railShowApps() {
        guard phase == .steps, growth == nil, !choices.isEmpty else { return }
        rail.revealAddButton()
        let opened = AddPanel(
            host: panel.frame, choices: choices, palette: palette,
            rail: AddPanel.Rail(
                button: { [rail] in rail.center(of: rail.add) },
                insert: { [rail] in rail.insert($0, url: $1) },
                land: { [rail] in rail.land() }
            ),
            onChooseOther: nil,
            onClose: { [weak self] in
                guard let self else { return }
                self.rail.setHidden(false, self.rail.add)
                self.growth = nil
                self.showHint()
            }
        )
        growth = opened
        showHint()
        opened.open()
        rail.setHidden(true, rail.add)
    }

    func railShowSettings() {
        let menu = NSMenu()
        menu.addItem(ActionItem("重新开始练习") { [weak self] in self?.start() })
        if phase != .finished { menu.addItem(ActionItem("跳过练习") { [weak self] in self?.finish() }) }
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    func railShowUpdate() {}
}

private final class PracticePanel: NSPanel {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// 练习用的底板，拖空白处移动。
private final class PracticePlate: PlateView {
    var palette = Palette.light { didSet { needsDisplay = true } }
    var onMove: ((Bool) -> Void)?
    private var grab: CGPoint?
    private var isMoving = false

    override func draw(_ dirtyRect: NSRect) {
        palette.backdrop.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: Metrics.hostRadius, yRadius: Metrics.hostRadius).fill()
    }

    override func mouseDown(with event: NSEvent) { grab = event.locationInWindow }

    override func mouseDragged(with event: NSEvent) {
        guard let window, let grab else { return }
        let mouse = NSEvent.mouseLocation
        let origin = CGPoint(x: mouse.x - grab.x, y: mouse.y - grab.y)
        if !isMoving {
            guard hypot(origin.x - window.frame.minX, origin.y - window.frame.minY) > 3 else { return }
            isMoving = true
            onMove?(true)
        }
        window.setFrameOrigin(origin)
    }

    override func mouseUp(with event: NSEvent) {
        grab = nil
        guard isMoving else { return }
        isMoving = false
        onMove?(false)
    }
}

/// 侧栏右边的内容：说明、空位或练习窗口。
private final class PracticePage: PlateView {
    enum Content {
        case message(String, String, [(String, () -> Void)])
        case empty(String)
        case app(PracticeApp)
    }

    private var body: NSView?

    override func mouseDown(with event: NSEvent) { superview?.mouseDown(with: event) }
    override func mouseDragged(with event: NSEvent) { superview?.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { superview?.mouseUp(with: event) }

    /// 画面里只有按钮能点，其余位置都用来移动窗口。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is DrawnButton ? hit : self
    }

    func show(_ content: Content, palette: Palette, fading: Bool) {
        wantsLayer = true
        layer?.cornerRadius = 14
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.backgroundColor = palette.surface.cgColor
        if fading {
            let fade = CATransition()
            fade.duration = 0.22
            layer?.add(fade, forKey: "fade")
        }
        body?.removeFromSuperview()
        let next: NSView
        switch content {
        case .app(let app): next = PracticeSheet(app: app, palette: palette, radius: 0)
        case .empty(let text): next = EmptySlot(text: text, palette: palette)
        case .message(let title, let detail, let buttons):
            let heading = NSTextField(labelWithString: title)
            heading.font = .systemFont(ofSize: 20, weight: .semibold)
            heading.textColor = palette.text
            let label = NSTextField(wrappingLabelWithString: detail)
            label.font = .systemFont(ofSize: 13)
            label.textColor = palette.secondaryText
            label.alignment = .center
            let row = NSStackView(views: buttons.enumerated().map { index, item in
                PillButton(item.0, style: index == 0 ? .primary : .secondary, palette: palette, handler: item.1)
            })
            row.spacing = 10
            let stack = NSStackView(views: [heading, label, row])
            stack.orientation = .vertical
            stack.spacing = 12
            stack.setCustomSpacing(20, after: label)
            stack.translatesAutoresizingMaskIntoConstraints = false
            let holder = PlateView()
            holder.addSubview(stack)
            NSLayoutConstraint.activate([
                stack.centerXAnchor.constraint(equalTo: holder.centerXAnchor),
                stack.centerYAnchor.constraint(equalTo: holder.centerYAnchor)
            ])
            next = holder
        }
        next.frame = bounds
        addSubview(next)
        body = next
    }
}

private final class EmptySlot: PlateView {
    private let text: String
    private let palette: Palette

    init(text: String, palette: Palette) {
        self.text = text
        self.palette = palette
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        let box = NSBezierPath(roundedRect: bounds.insetBy(dx: 24, dy: 24).offsetBy(dx: 0, dy: 0), xRadius: 12, yRadius: 12)
        box.lineWidth = 2
        box.setLineDash([8, 8], count: 2, phase: 0)
        palette.text.withAlphaComponent(0.14).setStroke()
        box.stroke()
        let label = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 14), .foregroundColor: palette.secondaryText
        ])
        let size = label.size()
        label.draw(at: CGPoint(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2))
    }
}

/// 侧栏与内容之间的进度，学会一个动作缝一针。
private final class PracticeSeam: PlateView {
    private var threads: [CAShapeLayer] = []
    private var sewn: Set<Int> = []

    init(count: Int) {
        super.init(frame: .zero)
        wantsLayer = true
        clipsToBounds = false
        threads = (0..<count).map { index in
            let thread = CAShapeLayer()
            let path = CGMutablePath()
            path.move(to: CGPoint(x: -9, y: 3))
            path.addLine(to: CGPoint(x: 9, y: -3))
            thread.path = path
            thread.lineWidth = 3
            thread.lineCap = .round
            thread.position = CGPoint(x: 12, y: 13 + CGFloat(index) * 24)
            layer?.addSublayer(thread)
            return thread
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    func show(_ next: Set<Int>, palette: Palette) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for (index, thread) in threads.enumerated() {
            thread.contentsScale = window?.backingScaleFactor ?? 2
            thread.strokeColor = next.contains(index) ? palette.seam.cgColor : palette.off.cgColor
        }
        CATransaction.commit()
        for index in next.subtracting(sewn) { pop(index, after: 0) }
        sewn = next
    }

    func celebrate() {
        for index in threads.indices { pop(index, after: 0.45 + Double(index) * 0.09) }
    }

    private func pop(_ index: Int, after delay: TimeInterval) {
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let spring = CASpringAnimation(keyPath: "transform.scale")
        spring.fromValue = 2.2
        spring.toValue = 1
        spring.stiffness = 260
        spring.damping = 13
        spring.duration = spring.settlingDuration
        spring.beginTime = CACurrentMediaTime() + delay
        threads[index].add(spring, forKey: delay > 0 ? "celebrate" : "pop")
    }
}

/// 目标图标外的脉冲圈，跟着图标走。
@MainActor
private final class PulseLayer {
    private let ring = CAShapeLayer()

    init() {
        let side: CGFloat = 48
        ring.bounds = CGRect(x: 0, y: 0, width: side, height: side)
        ring.path = CGPath(roundedRect: ring.bounds, cornerWidth: 14, cornerHeight: 14, transform: nil)
        ring.fillColor = nil
        ring.lineWidth = 2
    }

    func attach(to view: NSView?, palette: Palette) {
        guard let view, let host = view.layer else { return ring.removeFromSuperlayer() }
        ring.strokeColor = palette.seam.cgColor
        guard ring.superlayer !== host else { return }
        ring.removeFromSuperlayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        ring.position = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        CATransaction.commit()
        host.addSublayer(ring)
        guard !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else { return }
        let grow = CABasicAnimation(keyPath: "transform.scale")
        grow.fromValue = 0.95
        grow.toValue = 1.35
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.9
        fade.toValue = 0
        let both = CAAnimationGroup()
        both.animations = [grow, fade]
        both.duration = 1.2
        both.timingFunction = CAMediaTimingFunction(name: .easeOut)
        both.repeatCount = .infinity
        ring.add(both, forKey: "pulse")
    }
}

/// 开场：散开的窗口收拢到底板的位置。
@MainActor
private final class GatherView {
    private let view = PlateView()
    private lazy var panel = DragPanel(view: view)

    init(around host: NSRect, palette: Palette) {
        let area = host.insetBy(dx: -230, dy: -110)
        panel.setFrame(area, display: false)
        view.frame = NSRect(origin: .zero, size: area.size)
        view.wantsLayer = true
        let icons = [
            PracticeApp.note.icon, PracticeApp.icon("envelope.fill", 0x63B8FF, 0x2277E0), PracticeApp.icon("bubble.left.fill", 0x67DC86, 0x27AE55),
            PracticeApp.calendar.icon, PracticeApp.music.icon
        ]
        let places: [(CGFloat, CGFloat, CGFloat)] = [(0.13, 0.2, -8), (0.85, 0.18, 7), (0.16, 0.82, 6), (0.84, 0.8, -6), (0.5, 0.48, -2)]
        let middle = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
        let now = CACurrentMediaTime()
        for (index, place) in places.enumerated() {
            let card = CALayer()
            let image = Self.card(icons[index], palette: palette)
            card.contentsScale = 2
            card.contents = image.layerContents(forContentsScale: 2)
            card.bounds.size = image.size
            card.shadowOpacity = 0.3
            card.shadowRadius = 14
            card.shadowOffset = CGSize(width: 0, height: 8)
            card.position = middle
            card.opacity = 0
            let start = CGPoint(x: view.bounds.width * place.0, y: view.bounds.height * place.1), delay = Double(index) * 0.05
            let slide = CABasicAnimation(keyPath: "position")
            slide.fromValue = start
            slide.toValue = middle
            let turn = CABasicAnimation(keyPath: "transform.rotation")
            turn.fromValue = place.2 * .pi / 180
            turn.toValue = 0
            for animation in [slide, turn] {
                animation.beginTime = 0.55 + delay
                animation.duration = 0.7
                animation.fillMode = .both
                animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.6, 0, 0.2, 1)
            }
            let fade = CAKeyframeAnimation(keyPath: "opacity")
            fade.values = [0, 1, 1, 0]
            fade.keyTimes = [0, 0.12, 0.76, 1]
            fade.duration = 1.75
            let all = CAAnimationGroup()
            all.animations = [slide, turn, fade]
            all.duration = 1.75
            all.beginTime = now + 0.1
            all.fillMode = .both
            all.isRemovedOnCompletion = false
            card.add(all, forKey: "gather")
            view.layer?.addSublayer(card)
        }
    }

    /// 窗口收拢时调用 `onGathered`。
    func play(onGathered: @escaping @MainActor @Sendable () -> Void) {
        panel.orderFrontRegardless()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.4, execute: onGathered)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [self] in finish() }
    }

    func finish() { panel.orderOut(nil) }

    private static func card(_ icon: NSImage, palette: Palette) -> NSImage {
        NSImage(size: NSSize(width: 230, height: 170), flipped: false) { rect in
            NSBezierPath(roundedRect: rect, xRadius: 12, yRadius: 12).addClip()
            (palette.isDark ? NSColor.hex(0x2B2D33) : .white).setFill()
            rect.fill()
            (palette.isDark ? NSColor.hex(0x3A3D45) : .hex(0xECEFF6)).setFill()
            NSRect(x: 0, y: rect.maxY - 28, width: rect.width, height: 28).fill()
            icon.draw(in: NSRect(x: rect.midX - 36, y: rect.midY - 50, width: 72, height: 72))
            return true
        }
    }
}
