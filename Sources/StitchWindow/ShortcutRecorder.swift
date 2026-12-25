import AppKit
import StitchWindowCore

/// 录制一个快捷键：点一下开始，按下组合即保存。录制时 Esc 取消，⌫ 清除。
final class ShortcutRecorder: DrawnButton {
    private enum State: Equatable {
        case idle
        case recording
        case rejected(String)
    }

    /// 返回不能使用的原因；返回 `nil` 表示已保存。
    private let save: (Shortcut?) -> String?
    /// 开始和结束录制时调用。
    private let onRecording: (Bool) -> Void
    private var shortcut: Shortcut?
    private var phase = State.idle { didSet { needsDisplay = true } }
    /// 录制时正按着的修饰键。
    private var held: Shortcut.Modifiers = []
    private var monitor: Any?
    private var focusWatcher: NSObjectProtocol?

    init(
        label: String, shortcut: Shortcut?, palette: Palette,
        save: @escaping (Shortcut?) -> String?, onRecording: @escaping (Bool) -> Void
    ) {
        self.save = save
        self.onRecording = onRecording
        self.shortcut = shortcut
        super.init(title: label, type: .momentaryPushIn, palette: palette) { ($0 as? ShortcutRecorder)?.begin() }
        updateAccessibility()
    }

    var isRecording: Bool { monitor != nil }

    override var intrinsicContentSize: NSSize { NSSize(width: 148, height: 26) }
    override var shape: NSBezierPath { NSBezierPath(roundedRect: bounds.insetBy(dx: 1, dy: 1), xRadius: 7, yRadius: 7) }

    // MARK: - 录制

    private func begin() {
        guard !isRecording else { return end() }
        onRecording(true)
        held = []
        phase = .recording
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .flagsChanged, .leftMouseDown]) { [weak self] event in
            guard let self else { return event }
            return MainActor.assumeIsolated { self.handle(event) } ? nil : event
        }
        // 切到其他应用时不能一直占着，否则已有的快捷键会失效。
        focusWatcher = NotificationCenter.default.addObserver(
            forName: NSWindow.didResignKeyNotification, object: window, queue: .main
        ) { [weak self] _ in MainActor.assumeIsolated { self?.end() } }
    }

    private func end() {
        guard let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
        focusWatcher.map(NotificationCenter.default.removeObserver)
        focusWatcher = nil
        phase = .idle
        updateAccessibility()
        onRecording(false)
    }

    /// 返回事件是否已处理。
    private func handle(_ event: NSEvent) -> Bool {
        switch event.type {
        case .flagsChanged:
            let now = Shortcut.Modifiers(event.modifierFlags)
            // 不能使用的原因要留到用户重新按键，松开修饰键时不清掉。
            let isPressing = !now.isSubset(of: held)
            held = now
            if case .rejected = phase, !isPressing { return true }
            phase = .recording
            return true
        case .keyDown:
            let candidate = Shortcut(keyCode: Int(event.keyCode), modifiers: Shortcut.Modifiers(event.modifierFlags))
            if event.isARepeat { return true }
            if candidate.modifiers.isEmpty, event.keyCode == 53 {
                end()
            } else if candidate.modifiers.isEmpty, [51, 117].contains(event.keyCode) {
                commit(nil)
            } else {
                commit(candidate)
            }
            return true
        default:
            // 点到别处就结束录制，点击本身照常生效。
            let isInside = event.window === window && bounds.contains(convert(event.locationInWindow, from: nil))
            if !isInside { end() }
            return false
        }
    }

    private func commit(_ candidate: Shortcut?) {
        if let reason = save(candidate) {
            phase = .rejected(reason)
            NSSound.beep()
        } else {
            shortcut = candidate
            end()
        }
    }

    override func viewWillMove(toWindow newWindow: NSWindow?) {
        super.viewWillMove(toWindow: newWindow)
        if newWindow == nil { end() }
    }

    // MARK: - 清除

    private var canClear: Bool { shortcut != nil && !isRecording }
    private var clearArea: NSRect { NSRect(x: bounds.maxX - 26, y: 0, width: 26, height: bounds.height) }

    override func mouseDown(with event: NSEvent) {
        if canClear, clearArea.contains(convert(event.locationInWindow, from: nil)) {
            commit(nil)
            phase = .idle
            updateAccessibility()
        } else {
            super.mouseDown(with: event)
        }
    }

    private func updateAccessibility() {
        setAccessibilityValue(shortcut?.title ?? "未设置")
        setAccessibilityCustomActions(shortcut == nil ? [] : [
            NSAccessibilityCustomAction(name: "清除") { [weak self] in
                self?.commit(nil)
                self?.phase = .idle
                self?.updateAccessibility()
                return true
            }
        ])
    }

    // MARK: - 外观

    override func draw(_ dirtyRect: NSRect) {
        let content: (String, NSColor)
        let border: NSColor
        switch phase {
        case .idle:
            content = shortcut.map { ($0.title, palette.text) } ?? ("未设置", palette.secondaryText)
            border = palette.keyEdge
        case .recording:
            content = held.isEmpty ? ("按下快捷键", palette.accent) : (held.symbols, palette.accent)
            border = palette.accent
        case .rejected(let reason):
            content = (reason, palette.danger)
            border = palette.danger
        }
        (isHovering && !isRecording ? palette.hover : palette.key).setFill()
        shape.fill()
        border.setStroke()
        let outline = shape
        outline.lineWidth = isRecording ? 2 : 1
        outline.stroke()

        let title = text(content.0, size: 12, weight: isRecording ? .medium : .regular, color: content.1)
        let size = title.size()
        title.draw(at: NSPoint(x: (bounds.width - size.width) / 2, y: (bounds.height - size.height) / 2))
        if canClear, isHovering {
            NSImage.symbol("xmark", size: 9, color: palette.secondaryText)?.drawCentered(in: clearArea)
        }
    }
}
