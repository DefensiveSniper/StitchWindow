import AppKit
import StitchWindowCore

/// 底板内所有视图的基类。点击时不让底板升到应用窗口上方。
class PlateView: NSView {
    override var isFlipped: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func shouldDelayWindowOrdering(for event: NSEvent) -> Bool { true }
    override func mouseDown(with event: NSEvent) { NSApp.preventWindowOrdering() }
}

/// 应用栏中的一格：图标按钮或应用。内容放在 `tile` 里，悬停时整体放大。
class RailCell: PlateView {
    /// 图标在系统模板里四周有留白，实际看到的图形约为这个大小。
    static let glyphSize: CGFloat = 35
    static let glyphRadius: CGFloat = 9

    var palette = Palette.light
    var onClick: (() -> Void)?
    /// 悬停时显示的名称。
    fileprivate var name: String { "" }
    fileprivate var onHover: ((RailCell, Bool) -> Void)?
    fileprivate let tile = CALayer()
    fileprivate var isHovering = false { didSet { if isHovering != oldValue { hoverChanged() } } }
    private var hoverArea: NSTrackingArea?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        // 拖动时的投影会超出格子。
        clipsToBounds = false
        tile.bounds = CGRect(x: 0, y: 0, width: 50, height: 50)
        layer?.addSublayer(tile)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 放大后仍然清晰所需的像素密度。
    fileprivate var contentScale: CGFloat { (window?.backingScaleFactor ?? 2) * Self.hoverScale }

    /// 按当前状态刷新 `tile` 里的内容，由子类实现。
    fileprivate func updateTile() {}

    fileprivate func withoutAnimation(_ changes: () -> Void) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        changes()
        CATransaction.commit()
    }

    override func layout() {
        super.layout()
        withoutAnimation { tile.position = CGPoint(x: bounds.midX, y: bounds.midY) }
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        withoutAnimation(updateTile)
    }

    // MARK: - 悬停

    private static let hoverScale: CGFloat = 1.2

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    /// 按着鼠标时收不到进出事件，松开后重新核对。
    func syncHover() {
        guard let window else { return }
        isHovering = bounds.contains(convert(window.mouseLocationOutsideOfEventStream, from: nil))
    }

    private func hoverChanged() {
        onHover?(self, isHovering)
        let scale = isHovering ? Self.hoverScale : 1
        let transform = CATransform3DMakeScale(scale, scale, 1)
        if !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let spring = CASpringAnimation(keyPath: "transform")
            spring.fromValue = tile.presentation()?.transform ?? tile.transform
            spring.toValue = transform
            spring.stiffness = 320
            spring.damping = 17
            spring.duration = spring.settlingDuration
            tile.add(spring, forKey: "hover")
        }
        withoutAnimation {
            tile.transform = transform
            updateTile()
        }
    }

    // MARK: - 点击

    override func mouseUp(with event: NSEvent) {
        if bounds.contains(convert(event.locationInWindow, from: nil)) { onClick?() }
    }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .button }
    override func accessibilityPerformPress() -> Bool {
        onClick?()
        return true
    }
}

/// 侧栏自己的按钮。外形与应用图标同样大小、同样圆角。
final class IconCell: RailCell {
    private let symbol: String
    private let title: String
    fileprivate override var name: String { title }
    private let isDashed: Bool
    private let shape = CAShapeLayer()
    private let glyph = CALayer()

    init(symbol: String, title: String, isDashed: Bool = false) {
        self.symbol = symbol
        self.title = title
        self.isDashed = isDashed
        super.init(frame: .zero)
        setAccessibilityLabel(title)
        let inset = (tile.bounds.width - Self.glyphSize) / 2
        shape.path = CGPath(
            roundedRect: tile.bounds.insetBy(dx: inset, dy: inset),
            cornerWidth: Self.glyphRadius, cornerHeight: Self.glyphRadius, transform: nil
        )
        shape.lineWidth = 1.2
        shape.lineDashPattern = [4, 3]
        glyph.frame = tile.bounds
        glyph.contentsGravity = .center
        tile.addSublayer(shape)
        tile.addSublayer(glyph)
    }

    func apply(_ palette: Palette) {
        self.palette = palette
        withoutAnimation(updateTile)
    }

    fileprivate override func updateTile() {
        shape.contentsScale = contentScale
        shape.fillColor = isHovering ? palette.hover.cgColor : nil
        shape.strokeColor = isDashed ? palette.secondaryText.withAlphaComponent(0.6).cgColor : nil
        glyph.contentsScale = contentScale
        glyph.contents = NSImage.symbol(symbol, size: 15, color: palette.text.withAlphaComponent(0.85))?
            .layerContents(forContentsScale: contentScale)
    }
}

final class AppCell: RailCell {
    static let height: CGFloat = 60

    private(set) var app: HostedApp
    fileprivate override var name: String { app.name }
    var isActive = false
    var onDrag: ((AppCell, NSEvent) -> Void)?
    var onDrop: ((AppCell, NSEvent) -> Void)?
    var makeMenu: (() -> NSMenu)?
    private var icon: NSImage?
    private let iconLayer = CALayer()
    private let ring = CAShapeLayer()
    private let badge = CALayer()
    fileprivate private(set) var pressLocation: NSPoint?
    private var isDragging = false

    init(app: HostedApp) {
        self.app = app
        super.init(frame: .zero)
        iconLayer.frame = tile.bounds.insetBy(dx: 4, dy: 4)
        iconLayer.contentsGravity = .resizeAspect
        ring.path = CGPath(roundedRect: tile.bounds.insetBy(dx: 1, dy: 1), cornerWidth: 14, cornerHeight: 14, transform: nil)
        ring.fillColor = nil
        ring.lineWidth = 2
        tile.addSublayer(ring)
        tile.addSublayer(iconLayer)
        tile.addSublayer(badge)
    }

    func update(_ app: HostedApp, icon: NSImage) {
        self.app = app
        self.icon = icon
        let label = app.badge.map { "\(app.name)，\($0) 条未读" } ?? app.name
        setAccessibilityLabel(label)
        withoutAnimation(updateTile)
    }

    fileprivate override func updateTile() {
        iconLayer.contentsScale = contentScale
        iconLayer.contents = icon?.layerContents(forContentsScale: contentScale)
        // 未运行的应用淡显，点击后启动。
        iconLayer.opacity = app.pid == nil ? 0.4 : 1
        ring.contentsScale = contentScale
        ring.strokeColor = palette.accent.cgColor
        ring.isHidden = !isActive
        badge.isHidden = app.badge == nil
        guard let count = app.badge else { return }
        let image = Self.badgeImage(count)
        badge.contentsScale = contentScale
        badge.frame = CGRect(origin: CGPoint(x: 50 - image.size.width, y: 0), size: image.size)
        badge.contents = image.layerContents(forContentsScale: contentScale)
    }

    private static func badgeImage(_ text: String) -> NSImage {
        let font = NSFont.monospacedDigitSystemFont(ofSize: 11, weight: .semibold)
        let label = NSAttributedString(string: text, attributes: [.font: font, .foregroundColor: Palette.light.onAccent])
        let size = label.size()
        let width = min(50, max(18, ceil(size.width) + 8))
        return NSImage(size: NSSize(width: width, height: 18), flipped: false) { rect in
            Palette.badge.setFill()
            NSBezierPath(roundedRect: rect, xRadius: 9, yRadius: 9).fill()
            let scale = min(1, (rect.width - 6) / size.width)
            NSGraphicsContext.current?.cgContext.scaleBy(x: scale, y: scale)
            label.draw(at: CGPoint(x: rect.midX / scale - size.width / 2, y: rect.midY / scale - size.height / 2))
            return true
        }
    }

    // MARK: - 点击与拖动

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        if event.modifierFlags.contains(.control) { return popUpMenu() }
        pressLocation = event.locationInWindow
        isDragging = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let pressLocation else { return }
        if !isDragging, hypot(event.locationInWindow.x - pressLocation.x, event.locationInWindow.y - pressLocation.y) > 5 { isDragging = true }
        if isDragging { onDrag?(self, event) }
    }

    override func mouseUp(with event: NSEvent) {
        pressLocation = nil
        if isDragging {
            isDragging = false
            onDrop?(self, event)
        } else {
            super.mouseUp(with: event)
        }
    }

    override func rightMouseDown(with event: NSEvent) { popUpMenu() }

    /// 菜单不挂在底板上弹出，否则系统会把底板提到应用窗口上方。
    private func popUpMenu() {
        onHover?(self, false)
        makeMenu?().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }

    override func accessibilityPerformShowMenu() -> Bool {
        guard let menu = makeMenu?() else { return false }
        return menu.popUp(positioning: nil, at: NSPoint(x: bounds.maxX, y: 0), in: self)
    }
}

/// 侧栏顶部的产品标识：平面图形加一行缝线，和下面可以点的应用区分开。
/// 不响应点击，和空白处一样可以拖动窗口。
private final class LogoView: PlateView {
    var palette = Palette.light { didSet { needsDisplay = true } }

    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .image }
    override func accessibilityLabel() -> String? { "StitchWindow" }

    override func draw(_ dirtyRect: NSRect) {
        ProductMark.draw(
            in: NSRect(x: bounds.midX - 16, y: 2, width: 32, height: 32 / ProductMark.aspectRatio),
            shapes: palette.secondaryText.withAlphaComponent(0.42), stitches: palette.seam
        )
        // 与应用列表之间的分隔。
        let stitches = NSBezierPath()
        stitches.lineWidth = 1.8
        stitches.lineCapStyle = .round
        for index in 0..<4 {
            let x = bounds.midX - 17.25 + CGFloat(index) * 10
            stitches.move(to: NSPoint(x: x, y: 42))
            stitches.line(to: NSPoint(x: x + 4.5, y: 42))
        }
        palette.seam.setStroke()
        stitches.stroke()
    }
}

@MainActor
protocol RailViewDelegate: AnyObject {
    func railShowApps()
    func railShowSettings()
    func railShowUpdate()
}

/// 发现新版本后出现在设置按钮上方。圆圈在更新时变成进度。
final class UpdateCell: RailCell {
    private var state = UpdateChecker.State.idle
    private let ring = CAShapeLayer()
    private let track = CAShapeLayer()
    private let glyph = CALayer()

    init() {
        super.init(frame: .zero)
        let circle = CGMutablePath()
        circle.addArc(
            center: CGPoint(x: tile.bounds.midX, y: tile.bounds.midY), radius: 17,
            startAngle: -.pi / 2, endAngle: .pi * 3 / 2, clockwise: false
        )
        for layer in [track, ring] {
            layer.path = circle
            layer.fillColor = nil
            layer.lineWidth = 2
            layer.lineCap = .round
            tile.addSublayer(layer)
        }
        glyph.frame = tile.bounds
        glyph.contentsGravity = .center
        tile.addSublayer(glyph)
    }

    fileprivate override var name: String {
        switch state {
        case .available(let release): return "更新到 \(release.version)"
        case .installing(_, let percent): return "正在更新 \(percent)%"
        default: return ""
        }
    }

    func show(_ state: UpdateChecker.State, palette: Palette) {
        self.state = state
        self.palette = palette
        setAccessibilityLabel(name)
        withoutAnimation(updateTile)
    }

    fileprivate override func updateTile() {
        var progress: CGFloat?
        if case .installing(_, let percent) = state { progress = CGFloat(percent) / 100 }
        [track, ring].forEach { $0.contentsScale = contentScale }
        track.isHidden = progress == nil
        track.strokeColor = palette.separator.cgColor
        ring.strokeColor = palette.seam.cgColor
        ring.lineDashPattern = progress == nil ? [5, 4] : nil
        ring.strokeEnd = progress ?? 1
        ring.fillColor = isHovering && progress == nil ? palette.hover.cgColor : nil
        glyph.contentsScale = contentScale
        glyph.contents = NSImage.symbol("arrow.down", size: 15, color: palette.seam)?.layerContents(forContentsScale: contentScale)
    }
}

/// 左侧应用栏。
final class RailView: PlateView {
    weak var delegate: RailViewDelegate?

    private let controller: StitchController
    private var palette = Palette.light
    private let scroll = NSScrollView()
    private let list = PlateView()
    private var cells: [AppCell] = []
    private var drag: Drag?
    private var springs: [ObjectIdentifier: Spring] = [:]
    private lazy var clock = FrameClock(view: self) { [weak self] in self?.advance(by: $0) }
    private let logo = LogoView()
    let add = IconCell(symbol: "plus", title: "添加应用", isDashed: true)
    private let settings = IconCell(symbol: "gearshape", title: "设置")
    let update = UpdateCell()

    init(controller: StitchController) {
        self.controller = controller
        super.init(frame: .zero)
        wantsLayer = true
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = false
        scroll.verticalScrollElasticity = .none
        scroll.documentView = list
        list.addSubview(add)
        [logo, scroll, update, settings].forEach(addSubview)
        [add, update, settings].forEach(showName)
        update.isHidden = true
        update.onClick = { [weak self] in self?.delegate?.railShowUpdate() }

        add.onClick = { [weak self] in self?.delegate?.railShowApps() }
        settings.onClick = { [weak self] in self?.delegate?.railShowSettings() }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    /// 列表里没有应用的区域也算空白处，可以拖动窗口。
    override func hitTest(_ point: NSPoint) -> NSView? {
        guard let hit = super.hitTest(point) else { return nil }
        return hit is RailCell ? hit : self
    }

    override func scrollWheel(with event: NSEvent) { scroll.scrollWheel(with: event) }

    let nameTag = NameTag()

    private func showName(_ cell: RailCell) {
        cell.onHover = { [weak self] cell, isHovering in
            guard let self else { return }
            if isHovering, self.drag == nil { self.nameTag.show(cell.name, for: cell, palette: self.palette) }
            else { self.nameTag.hide(for: cell) }
        }
    }

    /// 指针是否在侧栏上。
    private(set) var isHovering = false { didSet { if isHovering != oldValue { onHoverChange?() } } }
    var onHoverChange: (() -> Void)?
    private var hoverArea: NSTrackingArea?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true }
    override func mouseExited(with event: NSEvent) { isHovering = false }

    override func mouseDown(with event: NSEvent) {
        super.mouseDown(with: event)
        superview?.mouseDown(with: event)
    }

    override func mouseDragged(with event: NSEvent) { superview?.mouseDragged(with: event) }
    override func mouseUp(with event: NSEvent) { superview?.mouseUp(with: event) }

    func reload(palette: Palette) {
        self.palette = palette
        layer?.backgroundColor = palette.surface.cgColor
        layer?.cornerRadius = 28
        layer?.cornerCurve = .continuous
        reloadUpdate()
        [add, settings].forEach { $0.apply(palette) }
        logo.palette = palette

        var reusable = Dictionary(uniqueKeysWithValues: cells.map { ($0.app.id, $0) })
        let known = cells.count
        let isShown = window?.isVisible == true && drag == nil && !clock.isRunning
        cells = controller.apps.map { app in
            let cell = reusable.removeValue(forKey: app.id) ?? makeCell(app)
            cell.palette = palette
            if !controller.isGrouping { cell.isHidden = false }
            cell.isActive = app.id == controller.activeID
            cell.update(app, icon: controller.icon(for: app))
            return cell
        }
        reusable.values.forEach { $0.removeFromSuperview() }
        // 拖动途中列表有增减时，原来的位置计算不再成立。
        if let drag, drag.plan.count != cells.count || !cells.contains(where: { $0 === drag.cell }) {
            drag.cell.tile.isHidden = false
            drag.preview.finish(detaching: false)
            finishMotion()
        }
        if isShown, cells.count > known { makeRoom() }
        needsLayout = true
    }

    // MARK: - 新增应用

    /// 正从新增面板飞过来的应用，落下前先不显示。
    private var arriving: (id: String, url: URL)?

    /// 新应用直接出现在自己的位置，新增按钮由弹簧推开。
    private func makeRoom() {
        for (index, cell) in cells.enumerated() where cell.frame.minY == 0 {
            cell.setFrameOrigin(slot(index).origin)
            cell.tile.isHidden = cell.app.id == arriving?.id
        }
        clock.start()
    }

    /// 按钮中心的屏幕坐标。
    func center(of cell: RailCell) -> CGPoint {
        window?.convertPoint(toScreen: cell.convert(CGPoint(x: cell.bounds.midX, y: cell.bounds.midY), to: nil)) ?? .zero
    }

    func revealAddButton() { add.scrollToVisible(add.bounds) }

    /// 面板展开期间由面板画出按钮，悬停放大的虚线框不能从后面露出来。
    func setHidden(_ hidden: Bool, _ cell: RailCell) {
        cell.withoutAnimation { cell.tile.isHidden = hidden }
        if !hidden { cell.syncHover() }
    }

    private func reloadUpdate() {
        let isHidden = controller.updates.available == nil
        if update.isHidden != isHidden {
            update.isHidden = isHidden
            needsLayout = true
        }
        update.show(controller.updates.state, palette: palette)
        if !isHidden, update.isHovering { nameTag.show(update.name, for: update, palette: palette) }
    }

    /// 加入应用并返回它在侧栏里的中心。
    func insert(_ bundleID: String, url: URL) -> CGPoint? {
        arriving = (bundleID, url)
        controller.add(url, opening: false)
        guard let index = cells.firstIndex(where: { $0.app.id == bundleID }) else {
            arriving = nil
            return nil
        }
        return screenPoint(CGPoint(x: slot(index).midX, y: slot(index).midY))
    }

    /// 图标落下后再切换过去。查找和移动窗口会占用主线程，放在飞行途中会卡顿。
    func land() {
        guard let (id, url) = arriving else { return }
        arriving = nil
        if let cell = cells.first(where: { $0.app.id == id }) {
            cell.withoutAnimation { cell.tile.isHidden = false }
        }
        DispatchQueue.main.async { [controller] in
            // 图标落下前用户可能已经移除该应用。
            guard controller.apps.contains(where: { $0.id == id }) else { return }
            controller.add(url)
        }
    }

    private func screenPoint(_ point: CGPoint) -> CGPoint {
        window?.convertPoint(toScreen: list.convert(point, to: nil)) ?? .zero
    }

    private func makeCell(_ app: HostedApp) -> AppCell {
        let cell = AppCell(app: app)
        showName(cell)
        let id = app.id
        cell.onClick = { [weak self] in self?.controller.activate(id) }
        cell.makeMenu = { [weak self] in self?.menu(for: id) ?? NSMenu() }
        cell.onDrag = { [weak self] cell, event in self?.dragged(cell, event) }
        cell.onDrop = { [weak self] cell, event in self?.dropped(cell, event) }
        cell.setFrameSize(NSSize(width: bounds.width, height: AppCell.height))
        list.addSubview(cell)
        return cell
    }

    override func layout() {
        super.layout()
        let width = bounds.width
        let button: CGFloat = 52
        logo.frame = NSRect(x: 0, y: 14, width: width, height: 50)
        settings.frame = NSRect(x: 0, y: bounds.height - button - 6, width: width, height: button)
        update.frame = settings.frame.offsetBy(dx: 0, dy: -button)
        let bottom = update.isHidden ? settings.frame.minY : update.frame.minY
        let top = logo.frame.maxY - 9
        scroll.frame = NSRect(x: 0, y: top, width: width, height: max(0, bottom - top - 4))
        layoutCells()
    }

    private func layoutCells() {
        // 移动过程中位置由弹簧决定。
        if !clock.isRunning {
            for (index, cell) in movable.enumerated() { cell.frame = slot(index) }
        }
        list.setFrameSize(NSSize(width: bounds.width, height: max(scroll.bounds.height, slot(cells.count).maxY + 4)))
    }

    private func slot(_ index: Int) -> NSRect {
        NSRect(x: 0, y: CGFloat(index) * AppCell.height + 15, width: bounds.width, height: AppCell.height)
    }

    // MARK: - 拖动排序

    /// 正在拖动的应用。`grab` 是按下时指针相对图标中心的偏移，避免一开始拖就跳一下。
    private struct Drag {
        let cell: AppCell
        let plan: DragReorder
        let grab: CGPoint
        let preview: RailDragPreview
        var travel: CGFloat = 0
        var detaching = false
    }

    /// 从上到下参与移动的格子。新增按钮排在最后，只会被推开。
    private var movable: [RailCell] { cells.filter { !$0.isHidden } + [add] }

    private func dragged(_ cell: AppCell, _ event: NSEvent) {
        guard let window else { return }
        let pointer = list.convert(event.locationInWindow, from: nil)
        if drag?.cell !== cell {
            guard !controller.isGrouping, let press = cell.pressLocation,
                  let index = cells.firstIndex(where: { $0 === cell }) else { return }
            let start = list.convert(press, from: nil)
            let grab = CGPoint(x: start.x - cell.frame.midX, y: start.y - cell.frame.midY)
            let preview = RailDragPreview(image: controller.icon(for: cell.app), palette: palette, stage: controller.stageEnabled)
            drag = Drag(cell: cell, plan: DragReorder(source: index, count: cells.count), grab: grab, preview: preview)
            cell.tile.isHidden = true
            nameTag.hide()
            clock.start()
        }
        guard var drag else { return }
        drag.detaching = shouldDetach(event)
        let start = slot(drag.plan.source).midY
        drag.travel = drag.plan.limited((pointer.y - drag.grab.y - start) / AppCell.height)
        let point = window.convertPoint(toScreen: event.locationInWindow)
        let center = CGPoint(x: point.x - drag.grab.x, y: point.y + drag.grab.y)
        let hint: String
        if !drag.detaching { hint = "" }
        else if cell.app.pid == nil { hint = "松开以移出侧栏" }
        else if drag.preview.overStrip(point) { hint = "松开以移出分组" }
        else { hint = "松开以放到桌面" }
        drag.preview.move(to: center, hint: hint)
        self.drag = drag
    }

    private func shouldDetach(_ event: NSEvent) -> Bool {
        DragReorder.detaches(pointerX: convert(event.locationInWindow, from: nil).x, railWidth: bounds.width)
    }

    private func dropped(_ cell: AppCell, _ event: NSEvent) {
        guard let drag, drag.cell === cell else { return }
        self.drag = nil
        cell.tile.isHidden = false
        // 按下时底板被降到普通层以下，系统分组核对前先恢复窗口层级。
        controller.reorderNow()
        guard !controller.isGrouping else { return drag.preview.finish(detaching: false) }
        if let window, shouldDetach(event) {
            let point = window.convertPoint(toScreen: event.locationInWindow)
            let strip = drag.preview.overStrip(point)
            drag.preview.finish(detaching: true, intoStrip: strip)
            if strip {
                controller.remove(cell.app.id)
                // 系统移出菜单异步完成，等待期间保留已经补好的空位。
                if controller.isGrouping { cell.isHidden = true }
            } else {
                controller.releaseToDesktop(cell.app.id, at: point)
            }
        } else {
            drag.preview.finish(detaching: false)
            let destination = drag.plan.destination(travel: drag.travel)
            if destination != drag.plan.source { controller.move(cell.app.id, to: destination) }
        }
        cells.forEach { $0.syncHover() }
    }

    /// 被拖的图标紧跟指针，其余由弹簧带向各自的位置。
    private func advance(by time: TimeInterval) {
        let isSimplified = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        var isResting = drag == nil
        for (index, cell) in movable.enumerated() {
            let place = drag.map { $0.plan.position(of: index, travel: $0.travel, detaching: $0.detaching) } ?? CGFloat(index)
            let target = slot(0).minY + place * AppCell.height
            var spring = springs[ObjectIdentifier(cell)] ?? Spring(position: cell.frame.minY)
            if cell === drag?.cell {
                spring.velocity = 0
                spring.position = target
            } else if isSimplified {
                spring = Spring(position: slot(0).minY + place.rounded() * AppCell.height)
            } else {
                spring.advance(to: target, by: time)
                isResting = isResting && spring.isResting(at: target)
            }
            springs[ObjectIdentifier(cell)] = spring
            cell.setFrameOrigin(NSPoint(x: 0, y: spring.position))
        }
        if isResting { finishMotion() }
    }

    private func finishMotion() {
        clock.stop()
        springs = [:]
        drag = nil
        layoutCells()
    }

    // MARK: - 右键菜单

    private func menu(for id: String) -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ActionItem("切换到此应用") { [weak self] in self?.controller.activate(id) })
        menu.addItem(ActionItem("移到首位") { [weak self] in self?.controller.move(id, to: 0) })
        menu.addItem(.separator())
        menu.addItem(ActionItem("从窗口中移除") { [weak self] in self?.controller.remove(id) })
        return menu
    }
}

/// 用闭包响应的菜单项。
final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, key: String = "", isOn: Bool = false, handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: key)
        target = self
        state = isOn ? .on : .off
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func run() { handler() }
}
