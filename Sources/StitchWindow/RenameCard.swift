import AppKit

/// 输入窗口名称的卡片，与菜单同一样式。
///
/// 输入法需要真正的键盘焦点，因此面板可以成为键盘窗口，但不激活本应用：正在使用的应用仍在前台，台前调度的分组不变，
/// 收起后键盘自动回到它那里。回车和 Esc 由文本框处理，不登记全局按键，否则会抢走输入法选词用的按键。
@MainActor
final class RenameCard: NSObject, NSTextFieldDelegate {
    fileprivate static let size = NSSize(width: 264 + PopupCard.inset * 2, height: 125 + PopupCard.inset * 2)

    private var panel: RenamePanel?
    private var field: NSTextField?
    private var monitor: Any?
    private var onSave: (String) -> Void = { _ in }

    var isOpen: Bool { panel != nil }

    func open(_ name: String, placeholder: String, beside cell: NSView, palette: Palette, onSave: @escaping (String) -> Void) {
        close()
        guard let place = PopupCard.place(Self.size, beside: cell) else { return }
        self.onSave = onSave
        let origin = PopupCard.fit(place.origin, size: Self.size, near: NSPoint(x: place.origin.x, y: place.seam))
        let view = RenameView(
            name: name, placeholder: placeholder, seamY: place.seam - origin.y, palette: palette,
            onSave: { [weak self] in self?.save() }, onCancel: { [weak self] in self?.close() }
        )
        view.field.delegate = self
        let panel = RenamePanel(view: view)
        panel.ignoresMouseEvents = false
        panel.title = RenameView.title
        panel.appearance = NSAppearance(named: palette.isDark ? .darkAqua : .aqua)
        panel.onClose = { [weak self] in self?.close() }
        panel.setFrame(NSRect(origin: origin, size: Self.size), display: false)
        self.panel = panel
        field = view.field
        panel.makeKeyAndOrderFront(nil)
        panel.makeFirstResponder(view.field)
        // 点其他应用时面板会失去键盘焦点。侧栏不接收键盘焦点，点它要单独判断。
        // 不监听全局点击，输入法的候选窗口属于另一个进程，点选候选词时不能收起。
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] event in
            MainActor.assumeIsolated {
                if let self, event.window !== self.panel { self.close() }
            }
            return event
        }
    }

    /// 不保存直接收起。
    func close() {
        guard let panel else { return }
        self.panel = nil
        field = nil
        onSave = { _ in }
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        panel.onClose = nil
        panel.orderOut(nil)
    }

    private func save() {
        guard let panel, let field else { return }
        // 点「保存」时可能还有没选定的拼音，先结束输入再取值。
        panel.makeFirstResponder(nil)
        let (name, onSave) = (field.stringValue, onSave)
        close()
        onSave(name)
    }

    /// 输入法正在选词时，回车和 Esc 归输入法使用，不会到这里。
    func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline): save()
        case #selector(NSResponder.cancelOperation): close()
        default: return false
        }
        return true
    }
}

private final class RenamePanel: DragPanel {
    var onClose: (() -> Void)?
    override var canBecomeKey: Bool { true }

    override func resignKey() {
        super.resignKey()
        onClose?()
    }

    /// ⌘W 只收起卡片，不能落到主菜单里的「关闭这个窗口」。
    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
              event.charactersIgnoringModifiers == "w" else { return super.performKeyEquivalent(with: event) }
        onClose?()
        return true
    }
}

private final class RenameView: NSView {
    static let title = "重命名当前窗口分组"

    let field = NSTextField()
    private let seamY: CGFloat
    private let palette: Palette
    private let box: NSRect

    init(name: String, placeholder: String, seamY: CGFloat, palette: Palette, onSave: @escaping () -> Void, onCancel: @escaping () -> Void) {
        self.seamY = seamY
        self.palette = palette
        let bounds = NSRect(origin: .zero, size: RenameCard.size)
        let card = bounds.insetBy(dx: PopupCard.inset, dy: PopupCard.inset)
        box = NSRect(x: card.minX + 14, y: card.maxY - 68, width: card.width - 28, height: 34)
        super.init(frame: bounds)
        let font = NSFont.systemFont(ofSize: 13)
        field.stringValue = name
        field.placeholderAttributedString = NSAttributedString(string: placeholder, attributes: [
            .font: font, .foregroundColor: palette.secondaryText.withAlphaComponent(0.7)
        ])
        field.font = font
        field.textColor = palette.text
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.usesSingleLineMode = true
        field.cell?.isScrollable = true
        field.setAccessibilityLabel("窗口分组名称")

        let hint = NSTextField(labelWithString: "留空恢复自动名称")
        hint.font = .systemFont(ofSize: 11)
        hint.textColor = palette.secondaryText
        let save = PillButton("保存", style: .primary, palette: palette, handler: onSave)
        let cancel = PillButton("取消", style: .plain, palette: palette, handler: onCancel)
        [field, hint, cancel, save].forEach(addSubview)
        for button in [cancel, save] { button.setFrameSize(button.intrinsicContentSize) }
        hint.sizeToFit()
        field.frame = NSRect(x: box.minX + 8, y: box.midY - 8.5, width: box.width - 16, height: 17)
        let row = box.minY - 12 - save.frame.height
        save.setFrameOrigin(NSPoint(x: box.maxX - save.frame.width, y: row))
        cancel.setFrameOrigin(NSPoint(x: save.frame.minX - 4 - cancel.frame.width, y: row))
        hint.setFrameOrigin(NSPoint(x: box.minX + 4, y: row + (save.frame.height - hint.frame.height) / 2))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func draw(_ dirtyRect: NSRect) {
        PopupCard.draw(in: bounds, name: Self.title, seamY: seamY, palette: palette)
        let shape = NSBezierPath(roundedRect: box, xRadius: 8, yRadius: 8)
        palette.surface.setFill()
        shape.fill()
        shape.lineWidth = 1.5
        palette.accent.setStroke()
        shape.stroke()
    }
}
