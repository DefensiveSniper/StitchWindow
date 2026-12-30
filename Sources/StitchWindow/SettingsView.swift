import AppKit
import StitchWindowCore

/// 设置窗口的内容。外形与主窗口一致：左侧分类栏和右侧内容由缝线连在一起。
final class SettingsView: NSView {
    static let width: CGFloat = 580

    fileprivate enum Page: String, CaseIterable {
        case general = "通用"
        case stage = "台前调度"
        case shortcuts = "快捷键"

        var symbol: String {
            switch self {
            case .general: return "gearshape"
            case .stage: return "squares.leading.rectangle"
            case .shortcuts: return "keyboard"
            }
        }

        /// 窗口高度随内容变化。
        @MainActor var height: CGFloat {
            switch self {
            case .general: return UsageReporter.isAvailable ? 530 : 478
            case .stage: return 370
            case .shortcuts: return 624
            }
        }
    }

    private static let margin: CGFloat = 10
    private static let railWidth: CGFloat = 164
    private static let pageInset: CGFloat = 26
    private static var pageWidth: CGFloat { width - railWidth - margin * 3 - pageInset * 2 }

    private let windows: StitchWindows
    private var settings: AppSettings { windows.settings }
    private var stageEnabled: Bool { StageGrouper.enabled }
    private let onPractice: () -> Void
    private let rail = NSView()
    private let content = NSView()
    private var page = Page.general
    private var palette: Palette
    private var wasStageEnabled: Bool
    private var navigation: [NavigationButton] = []
    private var themeTiles: [ThemeTile] = []
    private var recorders: [ShortcutRecorder] = []
    private var shownApps: [String] = []
    private var shownUpdate = UpdateChecker.State.idle
    private weak var loginToggle: ToggleButton?
    private weak var updateToggle: ToggleButton?
    private weak var usageToggle: ToggleButton?
    private weak var loginMessage: NSTextField?

    init(windows: StitchWindows, onPractice: @escaping () -> Void) {
        self.windows = windows
        self.onPractice = onPractice
        palette = .current(windows.settings.preferences.theme)
        wasStageEnabled = StageGrouper.enabled
        super.init(frame: NSRect(x: 0, y: 0, width: Self.width, height: page.height))
        for card in [rail, content] {
            card.wantsLayer = true
            card.layer?.cornerRadius = 14
            card.layer?.cornerCurve = .continuous
            addSubview(card)
        }
        let height = page.height - Self.margin * 2
        rail.frame = NSRect(x: Self.margin, y: Self.margin, width: Self.railWidth, height: height)
        content.frame = NSRect(
            x: rail.frame.maxX + Self.margin, y: Self.margin,
            width: Self.width - rail.frame.maxX - Self.margin * 2, height: height
        )
        for card in [rail, content] { card.autoresizingMask = .height }
        rebuild()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var intrinsicContentSize: NSSize { NSSize(width: Self.width, height: page.height) }
    override var isFlipped: Bool { true }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if (flags.isEmpty && event.keyCode == 53) || (flags == .command && event.charactersIgnoringModifiers == "w") {
            window?.close()
            return true
        }
        return super.performKeyEquivalent(with: event)
    }

    /// 状态变化后刷新。只有配色或分组状态改变时才重建页面，避免打断正在进行的操作。
    func reload() {
        let next = Palette.current(settings.preferences.theme)
        if next.isDark != palette.isDark || stageEnabled != wasStageEnabled {
            palette = next
            wasStageEnabled = stageEnabled
            let hadTileFocus = window?.firstResponder is ThemeTile
            rebuild()
            if hadTileFocus { window?.makeFirstResponder(themeTiles.first { $0.theme == settings.preferences.theme }) }
        }
        // 侧栏顺序变化后，每个位置对应的应用也变了。
        if page == .shortcuts, shownApps != windows.shownApps.map(\.id), !recorders.contains(where: \.isRecording) {
            show(.shortcuts)
        }
        if page == .general, shownUpdate != settings.updates.state { show(.general) }
        syncControls()
    }

    private func syncControls() {
        for tile in themeTiles { tile.state = tile.theme == settings.preferences.theme ? .on : .off }
        loginToggle?.state = settings.opensAtLogin ? .on : .off
        updateToggle?.state = settings.preferences.checksForUpdates ? .on : .off
        usageToggle?.state = settings.preferences.sharesUsage ? .on : .off
    }

    // MARK: - 框架

    private func rebuild() {
        rail.layer?.backgroundColor = palette.surface.cgColor
        content.layer?.backgroundColor = palette.surface.cgColor
        subviews.filter { $0 is SeamView }.forEach { $0.removeFromSuperview() }
        buildRail()
        show(page)
        let seam = SeamView(color: palette.seam)
        seam.autoresizingMask = .height
        seam.frame = NSRect(x: rail.frame.maxX - 7, y: rail.frame.minY, width: Self.margin + 14, height: rail.frame.height)
        addSubview(seam)
    }

    private func buildRail() {
        rail.subviews.forEach { $0.removeFromSuperview() }
        navigation = Page.allCases.map { page in
            NavigationButton(page: page, palette: palette) { [weak self] in self?.show(page) }
        }
        let list = NSStackView(views: navigation)
        list.orientation = .vertical
        list.spacing = 3

        let icon = NSImageView(image: NSApp.applicationIconImage)
        icon.imageScaling = .scaleProportionallyUpOrDown
        let version = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String
        let names = column([
            label("StitchWindow", size: 11.5, weight: .semibold),
            label(version.map { "版本 \($0)" } ?? "开发版本", size: 10.5, color: palette.secondaryText)
        ], spacing: 1)
        let about = NSStackView(views: [icon, names])
        about.spacing = 8

        for view in [list, about] {
            view.translatesAutoresizingMaskIntoConstraints = false
            rail.addSubview(view)
        }
        NSLayoutConstraint.activate([
            list.topAnchor.constraint(equalTo: rail.topAnchor, constant: 50),
            list.centerXAnchor.constraint(equalTo: rail.centerXAnchor),
            icon.widthAnchor.constraint(equalToConstant: 32),
            icon.heightAnchor.constraint(equalToConstant: 32),
            about.leadingAnchor.constraint(equalTo: rail.leadingAnchor, constant: 16),
            about.bottomAnchor.constraint(equalTo: rail.bottomAnchor, constant: -14)
        ])
    }

    private func show(_ page: Page) {
        self.page = page
        for button in navigation { button.state = button.page == page ? .on : .off }
        themeTiles = []
        recorders = []
        shownApps = windows.shownApps.map(\.id)
        content.subviews.forEach { $0.removeFromSuperview() }
        let view: NSView
        switch page {
        case .general: view = generalPage()
        case .stage: view = stagePage()
        case .shortcuts: view = shortcutsPage()
        }
        view.translatesAutoresizingMaskIntoConstraints = false
        content.addSubview(view)
        NSLayoutConstraint.activate([
            view.topAnchor.constraint(equalTo: content.topAnchor, constant: Self.pageInset),
            view.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: Self.pageInset),
            view.widthAnchor.constraint(equalToConstant: Self.pageWidth)
        ])
        syncControls()
        fitWindow()
    }

    /// 改变窗口高度时保持顶边不动。
    private func fitWindow() {
        guard let window, let current = window.contentView?.frame.height, current != page.height else { return }
        var frame = window.frame
        frame.origin.y += current - page.height
        frame.size.height += page.height - current
        window.setFrame(frame, display: true, animate: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    // MARK: - 各分类

    private func generalPage() -> NSView {
        themeTiles = Theme.allCases.map { theme in
            ThemeTile(theme: theme, palette: palette) { [weak self] in self?.settings.setTheme(theme) }
        }
        let tiles = NSStackView(views: themeTiles)
        tiles.distribution = .fillEqually
        tiles.spacing = 14
        tiles.widthAnchor.constraint(equalToConstant: Self.pageWidth).isActive = true

        let toggle = ToggleButton(label: "登录时自动启动", palette: palette) { [weak self] in self?.setOpensAtLogin($0) }
        loginToggle = toggle
        let message = label("", size: 11.5, color: palette.danger, wraps: true)
        message.isHidden = true
        loginMessage = message
        let automatic = ToggleButton(label: "自动检查更新", palette: palette) { [weak self] in
            self?.settings.setChecksForUpdates($0)
        }
        updateToggle = automatic
        let usage = ToggleButton(label: "匿名统计使用人数", palette: palette) { [weak self] in
            self?.settings.setSharesUsage($0)
        }
        usageToggle = usage
        let practice = PillButton("再练一遍", style: .secondary, palette: palette) { [weak self] in self?.onPractice() }
        let quit = PillButton("退出", style: .danger, palette: palette) { NSApp.terminate(nil) }
        let sharing: [(NSView, CGFloat)] = UsageReporter.isAvailable
            ? [(divider(), 14), (row("匿名统计使用人数", usage), 14)] : []
        return pageColumn("通用", [
            (tiles, 14),
            (divider(), 14),
            (row("登录时自动启动", toggle), 14),
            (message, 14),
            (divider(), 14),
            (row("自动检查更新", automatic), 11),
            (updateRow(), 11)
        ] + sharing + [
            (divider(), 11),
            (row("开场引导", practice), 11),
            (divider(), 11),
            (row("退出 StitchWindow", quit), 0)
        ])
    }

    private func updateRow() -> NSView {
        let updates = settings.updates
        shownUpdate = updates.state
        let title: String
        var action = "检查更新"
        switch updates.state {
        case .idle: title = "软件更新"
        case .checking: title = "正在检查…"
        case .latest: title = "已是最新版本"
        case .failed: (title, action) = ("无法连接 GitHub", "重试")
        case .available(let release):
            return row("有新版本 \(release.version)", PillButton("更新并重启", style: .primary, palette: palette) { updates.install() })
        case .installing(let release, let percent):
            return row("正在更新到 \(release.version)", label("\(percent)%", size: 13, color: palette.secondaryText))
        }
        return row(title, PillButton(action, style: .secondary, palette: palette) { updates.check() })
    }

    private func setOpensAtLogin(_ enabled: Bool) {
        do {
            try settings.setOpensAtLogin(enabled)
            loginMessage?.isHidden = true
        } catch {
            loginMessage?.stringValue = "设置失败：\(error.localizedDescription)"
            loginMessage?.isHidden = false
        }
        syncControls()
    }

    private func stagePage() -> NSView {
        let status = stageEnabled ? "台前调度已开启，加入的应用会自动合为一组。" : "台前调度已关闭，开启后会自动合组。"
        let note = label(status + "把缩略图或同组窗口拖到侧栏，图标让出位置后松开即可加入。侧栏图标上下拖动排序，拖到桌面独立使用，拖到左侧缩略图区域移出分组。",
                         size: 13, color: palette.secondaryText, wraps: true)
        note.widthAnchor.constraint(equalToConstant: Self.pageWidth).isActive = true
        let picture = StagePicture(palette: palette)
        picture.widthAnchor.constraint(equalToConstant: Self.pageWidth).isActive = true
        picture.heightAnchor.constraint(equalToConstant: 150).isActive = true
        return pageColumn("台前调度", [(picture, 18), (note, 0)])
    }

    private func shortcutsPage() -> NSView {
        let shortcuts = settings.preferences.shortcutActions
        let reset = PillButton("恢复默认", style: .secondary, palette: palette) { [weak self] in
            self?.settings.resetShortcuts()
            self?.show(.shortcuts)
        }
        reset.isHidden = settings.usesStandardShortcuts
        var rows: [(NSView, CGFloat)] = [], cycling: [(NSView, CGFloat)] = []
        recorders = shortcuts.map { action, shortcut in
            let title: String
            switch action {
            case .position(let position): title = "第 \(position + 1) 个应用"
            case .previous: title = "切到上一个"
            case .next: title = "切到下一个"
            }
            let recorder = ShortcutRecorder(label: title + "的快捷键", shortcut: shortcut, palette: palette, save: { [weak self] in
                let problem = self?.settings.setShortcut($0, for: action)
                reset.isHidden = self?.settings.usesStandardShortcuts == true
                return problem
            }, onRecording: { [weak self] in self?.settings.setRecordingShortcut($0) })
            if case .position(let position) = action { rows.append((slotRow(position, recorder), 8)) }
            else { cycling.append((row(title, recorder), 8)) }
            return recorder
        }
        let through = ToggleButton(label: "循环时经过应用的每个窗口", palette: palette) { [weak self] in self?.settings.setCyclesWindows($0) }
        through.state = settings.preferences.cyclesWindows ? .on : .off
        cycling += [(row("循环时经过应用的每个窗口", through), 14), (divider(), 14)]
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let footer = NSStackView(views: [spacer, reset])
        footer.widthAnchor.constraint(equalToConstant: Self.pageWidth).isActive = true
        return pageColumn("快捷键", cycling + rows + [(footer, 0)])
    }

    /// 序号、最近使用的窗口在该位置的应用、快捷键。
    private func slotRow(_ position: Int, _ recorder: NSView) -> NSView {
        let apps = windows.shownApps
        let app = apps.indices.contains(position) ? apps[position] : nil
        let number = label("\(position + 1)", size: 12, color: palette.secondaryText)
        number.alignment = .right
        number.widthAnchor.constraint(equalToConstant: 16).isActive = true
        let icon = NSImageView()
        icon.image = app.map { NSWorkspace.shared.icon(forFile: $0.entry.path) }
        icon.widthAnchor.constraint(equalToConstant: 24).isActive = true
        icon.heightAnchor.constraint(equalToConstant: 24).isActive = true
        let name = label(app?.name ?? "—", size: 13, weight: .medium, color: app == nil ? palette.secondaryText : nil)
        name.lineBreakMode = .byTruncatingTail
        name.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [number, icon, name, spacer, recorder])
        row.widthAnchor.constraint(equalToConstant: Self.pageWidth).isActive = true
        return row
    }

    // MARK: - 排版

    /// `items` 中的数字是该项下方的间距。
    private func pageColumn(_ title: String, _ items: [(NSView, CGFloat)]) -> NSStackView {
        let heading = label(title, size: 18, weight: .semibold)
        let stack = column([heading] + items.map(\.0), spacing: 0)
        stack.setCustomSpacing(18, after: heading)
        for (view, spacing) in items { stack.setCustomSpacing(spacing, after: view) }
        return stack
    }

    private func row(_ title: String, _ control: NSView) -> NSView {
        let spacer = NSView()
        spacer.setContentHuggingPriority(.init(1), for: .horizontal)
        let row = NSStackView(views: [label(title, size: 13, weight: .medium), spacer, control])
        row.widthAnchor.constraint(equalToConstant: Self.pageWidth).isActive = true
        return row
    }

    private func column(_ views: [NSView], spacing: CGFloat) -> NSStackView {
        let stack = NSStackView(views: views)
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = spacing
        return stack
    }

    private func label(
        _ text: String, size: CGFloat, weight: NSFont.Weight = .regular, color: NSColor? = nil, wraps: Bool = false
    ) -> NSTextField {
        let label = wraps ? NSTextField(wrappingLabelWithString: text) : NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: size, weight: weight)
        label.textColor = color ?? palette.text
        if wraps {
            label.isSelectable = false
            label.preferredMaxLayoutWidth = Self.pageWidth
        }
        return label
    }

    private func divider() -> NSView {
        let line = NSView()
        line.wantsLayer = true
        line.layer?.backgroundColor = palette.separator.cgColor
        line.widthAnchor.constraint(equalToConstant: Self.pageWidth).isActive = true
        line.heightAnchor.constraint(equalToConstant: 1).isActive = true
        return line
    }
}

// MARK: - 控件

/// 自绘按钮的基类。保留 NSButton 的键盘操作与辅助功能，只替换外观。
class DrawnButton: NSButton {
    let palette: Palette
    private let handler: (DrawnButton) -> Void
    private(set) var isHovering = false
    private var hoverArea: NSTrackingArea?

    init(title: String, type: NSButton.ButtonType, palette: Palette, handler: @escaping (DrawnButton) -> Void) {
        self.palette = palette
        self.handler = handler
        super.init(frame: .zero)
        self.title = title
        setButtonType(type)
        isBordered = false
        target = self
        action = #selector(run)
        setAccessibilityLabel(title)
        setContentHuggingPriority(.required, for: .horizontal)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    @objc private func run() { handler(self) }

    /// 窗口可以从空白处拖动，按钮上的点击不能被当成拖动。
    override var mouseDownCanMoveWindow: Bool { false }
    /// 系统按钮会给单选和开关类型留出额外边距，自绘外观不需要。
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    /// 系统的单选和开关只响应标题文字附近的点击，这里让整个按钮都能点。
    override func mouseDown(with event: NSEvent) {
        guard isEnabled, let window else { return }
        var isInside = true
        highlight(true)
        window.trackEvents(
            matching: [.leftMouseDragged, .leftMouseUp], timeout: .infinity, mode: .eventTracking
        ) { event, stop in
            guard let event else { return }
            isInside = bounds.contains(convert(event.locationInWindow, from: nil))
            highlight(isInside)
            if event.type == .leftMouseUp { stop.pointee = true }
        }
        highlight(false)
        guard isInside else { return }
        setNextState()
        sendAction(action, to: target)
    }

    /// 焦点环沿用的外形。
    var shape: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: 9, yRadius: 9) }
    override var focusRingMaskBounds: NSRect { bounds }
    override func drawFocusRingMask() { shape.fill() }

    /// 只增加自己的区域。系统控件可能有自己的跟踪区域，不能一并移除。
    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let hoverArea { removeTrackingArea(hoverArea) }
        let area = NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self)
        addTrackingArea(area)
        hoverArea = area
    }

    override func mouseEntered(with event: NSEvent) { isHovering = true; needsDisplay = true }
    override func mouseExited(with event: NSEvent) { isHovering = false; needsDisplay = true }

    func text(_ string: String, size: CGFloat, weight: NSFont.Weight, color: NSColor) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [
            .font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color
        ])
    }
}

private final class NavigationButton: DrawnButton {
    let page: SettingsView.Page

    init(page: SettingsView.Page, palette: Palette, handler: @escaping () -> Void) {
        self.page = page
        super.init(title: page.rawValue, type: .radio, palette: palette) { _ in handler() }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 144, height: 37) }
    override var shape: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: 11, yRadius: 11) }

    override func draw(_ dirtyRect: NSRect) {
        let isOn = state == .on
        if isOn || isHovering || isHighlighted {
            (isOn ? palette.accent.withAlphaComponent(palette.isDark ? 0.18 : 0.12) : palette.subtle).setFill()
            shape.fill()
        }
        let color = isOn ? palette.accent : palette.text
        NSImage.symbol(page.symbol, size: 14, color: color)?.drawCentered(in: NSRect(x: 10, y: 0, width: 22, height: bounds.height))
        let title = text(title, size: 13, weight: isOn ? .semibold : .regular, color: color)
        title.draw(at: NSPoint(x: 41, y: (bounds.height - title.size().height) / 2))
    }
}

final class PillButton: DrawnButton {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    enum Style { case primary, secondary, danger, plain }
    private let style: Style

    init(_ title: String, style: Style, palette: Palette, handler: @escaping () -> Void) {
        self.style = style
        super.init(title: title, type: .momentaryPushIn, palette: palette) { _ in handler() }
    }

    private var foreground: NSColor {
        switch style {
        case .primary: return palette.onAccent
        case .secondary: return palette.text
        case .danger: return palette.danger
        case .plain: return palette.secondaryText
        }
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: ceil(text(title, size: 12.5, weight: .medium, color: foreground).size().width) + 30, height: 31)
    }

    override func draw(_ dirtyRect: NSRect) {
        let fill = style == .primary ? palette.accent : style == .plain ? palette.popup : palette.key
        (isHighlighted || isHovering ? fill.blended(withFraction: isHighlighted ? 0.18 : 0.08, of: palette.text) ?? fill : fill).setFill()
        shape.fill()
        let title = text(title, size: 12.5, weight: .medium, color: foreground)
        let size = title.size()
        title.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
    }
}

private final class ToggleButton: DrawnButton {
    init(label: String, palette: Palette, handler: @escaping (Bool) -> Void) {
        super.init(title: label, type: .switch, palette: palette) { handler($0.state == .on) }
    }

    override var intrinsicContentSize: NSSize { NSSize(width: 38, height: 22) }
    override var shape: NSBezierPath { NSBezierPath(roundedRect: bounds, xRadius: bounds.height / 2, yRadius: bounds.height / 2) }

    override func draw(_ dirtyRect: NSRect) {
        (state == .on ? palette.accent : palette.off).setFill()
        shape.fill()
        let side = bounds.height - 4
        let knob = NSRect(x: state == .on ? bounds.width - side - 2 : 2, y: 2, width: side, height: side)
        (state == .on && palette.isDark ? palette.onAccent : .white).setFill()
        NSBezierPath(ovalIn: knob).fill()
    }
}

/// 外观选项，用缩小的主窗口表示。
private final class ThemeTile: DrawnButton {
    let theme: Theme
    private static let ring: CGFloat = 5
    private static let previewHeight: CGFloat = 76

    init(theme: Theme, palette: Palette, handler: @escaping () -> Void) {
        self.theme = theme
        super.init(title: theme.title, type: .radio, palette: palette) { _ in handler() }
        setContentHuggingPriority(.init(1), for: .horizontal)
    }

    override var intrinsicContentSize: NSSize {
        NSSize(width: NSView.noIntrinsicMetric, height: Self.previewHeight + Self.ring * 2 + 22)
    }
    /// 选中框画在预览外侧，不参与对齐。
    override var alignmentRectInsets: NSEdgeInsets {
        NSEdgeInsets(top: Self.ring, left: Self.ring, bottom: 0, right: Self.ring)
    }
    private var preview: NSRect {
        NSRect(x: Self.ring, y: Self.ring, width: bounds.width - Self.ring * 2, height: Self.previewHeight)
    }
    override var shape: NSBezierPath { NSBezierPath(roundedRect: preview, xRadius: 11, yRadius: 11) }

    override func draw(_ dirtyRect: NSRect) {
        let isOn = state == .on
        NSGraphicsContext.saveGraphicsState()
        shape.addClip()
        drawWindow(theme == .dark ? .dark : .light)
        if theme == .system {
            let diagonal = NSBezierPath()
            diagonal.move(to: NSPoint(x: preview.minX + preview.width * 0.58, y: preview.minY))
            diagonal.line(to: NSPoint(x: preview.maxX, y: preview.minY))
            diagonal.line(to: NSPoint(x: preview.maxX, y: preview.maxY))
            diagonal.line(to: NSPoint(x: preview.minX + preview.width * 0.42, y: preview.maxY))
            diagonal.close()
            diagonal.addClip()
            drawWindow(.dark)
        }
        NSGraphicsContext.restoreGraphicsState()

        palette.separator.setStroke()
        shape.stroke()
        if isOn || isHovering {
            let ring = NSBezierPath(roundedRect: preview.insetBy(dx: -3.5, dy: -3.5), xRadius: 14, yRadius: 14)
            ring.lineWidth = 2.5
            (isOn ? palette.accent : palette.off).setStroke()
            ring.stroke()
        }
        let title = text(title, size: 12, weight: isOn ? .semibold : .regular, color: isOn ? palette.text : palette.secondaryText)
        let size = title.size()
        title.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: preview.maxY + Self.ring + 4))
    }

    private func drawWindow(_ sample: Palette) {
        sample.backdrop.setFill()
        preview.fill()
        sample.surface.setFill()
        let inner = preview.insetBy(dx: 9, dy: 9)
        let rail = NSRect(x: inner.minX, y: inner.minY, width: 20, height: inner.height)
        NSBezierPath(roundedRect: rail, xRadius: 7, yRadius: 7).fill()
        NSBezierPath(
            roundedRect: NSRect(x: rail.maxX + 6, y: inner.minY, width: inner.maxX - rail.maxX - 6, height: inner.height),
            xRadius: 7, yRadius: 7
        ).fill()
        for index in 0..<2 {
            sample.accent.withAlphaComponent(index == 0 ? 1 : 0.35).setFill()
            NSBezierPath(
                roundedRect: NSRect(x: rail.midX - 4.5, y: rail.minY + 7 + CGFloat(index) * 14, width: 9, height: 9),
                xRadius: 3, yRadius: 3
            ).fill()
        }
    }
}

private final class KeyCap: NSView {
    private let text: NSAttributedString
    private let palette: Palette

    init(_ key: String, palette: Palette) {
        self.palette = palette
        text = NSAttributedString(string: key, attributes: [
            .font: NSFont.systemFont(ofSize: 11.5), .foregroundColor: palette.text
        ])
        super.init(frame: .zero)
        setAccessibilityElement(true)
        setAccessibilityRole(.staticText)
        setAccessibilityValue(key)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override var intrinsicContentSize: NSSize { NSSize(width: max(26, ceil(text.size().width) + 14), height: 24) }

    override func draw(_ dirtyRect: NSRect) {
        palette.keyEdge.setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 6, yRadius: 6).fill()
        palette.key.setFill()
        let face = NSRect(x: 1, y: 1, width: bounds.width - 2, height: bounds.height - 3)
        NSBezierPath(roundedRect: face, xRadius: 5, yRadius: 5).fill()
        let size = text.size()
        text.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: face.midY - size.height / 2))
    }
}

/// 示意台前调度：左侧几个缩略图，中间是合为一组的窗口。
private final class StagePicture: NSView {
    private let palette: Palette

    init(palette: Palette) {
        self.palette = palette
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        func fill(_ rect: NSRect, _ radius: CGFloat, _ color: NSColor) {
            color.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
        }
        fill(bounds, 12, palette.backdrop)
        let left = bounds.midX - 118
        for index in 0..<3 {
            let thumbnail = NSRect(x: left, y: bounds.midY - 54 + CGFloat(index) * 39, width: 44, height: 30)
            if index == 1 { fill(thumbnail.offsetBy(dx: 5, dy: 5), 6, palette.accent.withAlphaComponent(0.3)) }
            fill(thumbnail, 6, index == 1 ? palette.accent : palette.off)
        }
        let group = NSRect(x: left + 70, y: bounds.midY - 52, width: 166, height: 104)
        fill(group, 13, palette.accent.withAlphaComponent(0.25))
        let rail = NSRect(x: group.minX + 8, y: group.minY + 8, width: 22, height: group.height - 16)
        fill(rail, 7, palette.surface)
        fill(NSRect(x: rail.maxX + 6, y: rail.minY, width: group.maxX - rail.maxX - 14, height: rail.height), 7, palette.surface)
    }
}

/// 连接分类栏与内容的缝线。
private final class SeamView: NSView {
    private let color: NSColor

    init(color: NSColor) {
        self.color = color
        super.init(frame: .zero)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override var isFlipped: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath()
        path.lineWidth = 3
        path.lineCapStyle = .round
        let count = (bounds.height / 88).rounded()
        let step = bounds.height / count
        for index in 0..<Int(count) {
            let y = step * (CGFloat(index) + 0.5)
            path.move(to: NSPoint(x: 2, y: y + 5))
            path.line(to: NSPoint(x: bounds.width - 2, y: y - 5))
        }
        color.setStroke()
        path.stroke()
    }
}
