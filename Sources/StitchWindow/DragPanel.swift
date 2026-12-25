import AppKit

/// 拖入蒙版和拖出图标跨进程显示，透明面板不接管鼠标和焦点。
@MainActor
final class DragPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    init(view: NSView) {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        ignoresMouseEvents = true
        animationBehavior = .none
        level = .floating
        collectionBehavior = [.canJoinAllApplications, .fullScreenNone, .ignoresCycle]
        contentView = view
    }
}

/// 预览脱离滚动视图，越过窗口边缘时仍跟随指针。
@MainActor
final class RailDragPreview {
    private let panel = DragPanel(view: NSView())
    private let icon = NSImageView()
    private let badge = NSView()
    private let caption = NSTextField(labelWithString: "")
    private let reduced = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private let stage: Bool
    private var strips: [CGRect] = []
    private var lastCheck: TimeInterval = 0
    private var hint = ""

    init(image: NSImage, palette: Palette, stage: Bool) {
        self.stage = stage
        panel.setContentSize(NSSize(width: 272, height: 160))
        icon.image = image
        icon.imageScaling = .scaleProportionallyUpOrDown
        icon.frame = iconFrame(48)
        icon.wantsLayer = true
        icon.layer?.shadowOpacity = 0.22
        icon.layer?.shadowOffset = CGSize(width: 0, height: -3)
        icon.layer?.shadowRadius = 5
        badge.wantsLayer = true
        badge.frame.size = NSSize(width: 116, height: 26)
        caption.frame = NSRect(x: 0, y: 5, width: 116, height: 16)
        badge.addSubview(caption)
        caption.alignment = .center
        caption.font = .systemFont(ofSize: 12, weight: .semibold)
        caption.textColor = palette.text
        badge.layer?.backgroundColor = palette.surface.cgColor
        badge.layer?.cornerRadius = 13
        badge.layer?.borderWidth = 1
        badge.layer?.borderColor = palette.separator.cgColor
        badge.alphaValue = 0
        panel.contentView?.addSubview(icon)
        panel.contentView?.addSubview(badge)
    }

    private func iconFrame(_ size: CGFloat) -> CGRect {
        CGRect(x: 136 - size / 2, y: 80 - size / 2, width: size, height: size)
    }

    func overStrip(_ point: CGPoint) -> Bool {
        guard stage else { return false }
        // 窗口遮住左侧列表时，缩略图会在指针靠近后滑出。
        let now = CACurrentMediaTime()
        if now - lastCheck > 0.15 {
            strips = StageGrouper.stripAreas()
            lastCheck = now
        }
        return strips.contains { $0.contains(point) }
    }

    func move(to center: CGPoint, hint text: String) {
        let frame = NSRect(x: center.x - 136, y: center.y - 80, width: 272, height: 160)
        panel.setFrameOrigin(frame.origin)
        if !panel.isVisible { panel.orderFrontRegardless() }
        if !text.isEmpty {
            let visible = NSScreen.screens.first { $0.frame.contains(center) }?.visibleFrame ?? frame
            // 靠近屏幕边缘时只挪提示，保持图标与指针的相对位置。
            let x = min(max(center.x - 58, visible.minX + 4), visible.maxX - 120)
            badge.setFrameOrigin(NSPoint(x: x - frame.minX, y: frame.minY + 14 < visible.minY ? 120 : 14))
        }
        guard text != hint else { return }
        hint = text
        if !text.isEmpty { caption.stringValue = text }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = reduced ? 0 : 0.15
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            icon.animator().frame = iconFrame(text.isEmpty ? 48 : 68)
            badge.animator().alphaValue = text.isEmpty ? 0 : 1
        }
    }

    func finish(detaching: Bool, intoStrip: Bool = false) {
        guard detaching, !reduced else { return panel.orderOut(nil) }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = 0.24
            context.timingFunction = CAMediaTimingFunction(name: .easeOut)
            badge.animator().alphaValue = 0
            icon.animator().frame = iconFrame(intoStrip ? 14 : 100)
            panel.animator().alphaValue = 0
        } completionHandler: { [panel] in
            panel.orderOut(nil)
        }
    }
}
