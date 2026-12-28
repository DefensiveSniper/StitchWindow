import AppKit
import StitchWindowCore

/// 侧栏图标的悬停名称标签。面板与底板等高，切换图标时只需移动标签。
@MainActor
final class NameTag {
    private static let height: CGFloat = 30
    /// 标签左边到图标中心的距离，缝线从这里向侧栏一侧伸出。
    private static let offset: CGFloat = 48
    private static let maxTextWidth: CGFloat = 220
    /// 比侧栏的其他动画快，鼠标一到就能看清。
    private static let speed: CGFloat = 2

    private let view = NSView()
    private lazy var panel = DragPanel(view: view)
    private lazy var clock = FrameClock(view: view) { [weak self] in self?.advance(by: $0) }
    private let tag = CAShapeLayer()
    private let text = CALayer()
    private let textMask = CALayer()
    private let stitches = CAShapeLayer()
    private weak var owner: NSView?
    private var isShown = false
    private var open = Spring(position: 0)
    private var middle = Spring(position: 0)
    private var width = Spring(position: 0)
    private var textWidth: CGFloat = 0

    init() {
        view.wantsLayer = true
        tag.lineWidth = 1
        tag.shadowColor = NSColor.black.cgColor
        tag.shadowRadius = 7
        tag.shadowOffset = CGSize(width: 0, height: -3)
        stitches.fillColor = nil
        stitches.lineWidth = 2.4
        stitches.lineCap = .round
        textMask.backgroundColor = .black
        text.mask = textMask
        [tag, text, stitches].forEach { view.layer?.addSublayer($0) }
    }

    /// `cell` 是图标所在的格子，标签跟着它走。
    func show(_ name: String, for cell: NSView, palette: Palette, in owner: NSWindow? = nil) {
        guard let window = owner ?? cell.window else { return }
        self.owner = cell
        isShown = true
        if panel.frame != window.frame || !panel.isVisible {
            var frame = window.frame
            frame.size.width = Metrics.railWidth + Self.maxTextWidth + 80
            panel.setFrame(frame, display: false)
        }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let scale = window.backingScaleFactor
        let image = Self.image(name, color: palette.text)
        textWidth = image.size.width
        text.contentsScale = scale
        text.contents = image.layerContents(forContentsScale: scale)
        text.bounds.size = image.size
        tag.contentsScale = scale
        stitches.contentsScale = scale
        tag.fillColor = palette.popup.cgColor
        tag.strokeColor = palette.separator.cgColor
        stitches.strokeColor = palette.seam.cgColor
        tag.shadowOpacity = palette.isDark ? 0.45 : 0.18
        CATransaction.commit()
        // 从看不见的状态出现时直接就位，只有换图标才滑动。
        if open.position < 0.05 {
            middle = Spring(position: target(cell))
            width = Spring(position: textWidth)
        }
        advance(by: 0)
        panel.orderFrontRegardless()
        clock.start()
    }

    /// 只有当前图标能收起标签，避免移到下一个图标时被上一个收掉。
    func hide(for cell: NSView) {
        if owner === cell { hide() }
    }

    func hide() {
        guard isShown else { return }
        isShown = false
        clock.start()
    }

    /// 底板移动或隐藏时，标签的位置不再成立。
    func hostChanged(to frame: NSRect?) {
        guard panel.isVisible else { return }
        if let frame, frame.origin == panel.frame.origin, frame.height == panel.frame.height { return }
        finish()
    }

    /// 不播放动画，立即收起。
    func close() { finish() }

    private func finish() {
        isShown = false
        open = Spring(position: 0)
        clock.stop()
        panel.orderOut(nil)
    }

    private func target(_ cell: NSView) -> CGFloat {
        cell.convert(NSPoint(x: cell.bounds.midX, y: cell.bounds.midY), to: nil).y
    }

    private func advance(by time: TimeInterval) {
        let goal: CGFloat = isShown ? 1 : 0
        let place = owner.flatMap { $0.window == nil ? nil : target($0) } ?? middle.position
        if NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            open = Spring(position: goal)
            middle = Spring(position: place)
            width = Spring(position: textWidth)
        } else {
            open.advance(to: goal, by: time * Self.speed)
            middle.advance(to: place, by: time * Self.speed)
            width.advance(to: textWidth, by: time * Self.speed)
        }
        if !isShown, open.position < 0.03 { return finish() }
        draw()
        // 各值的单位不同，展开程度按标签宽度换算后再判断是否静止。
        if isShown, abs(open.position - 1) < 0.002, abs(open.velocity) < 0.02,
           middle.isResting(at: place), width.isResting(at: textWidth) {
            open = Spring(position: 1)
            middle = Spring(position: place)
            width = Spring(position: textWidth)
            draw()
            clock.stop()
        }
    }

    private func draw() {
        let amount = max(open.position, 0)
        let left = Metrics.railWidth / 2 + Self.offset
        let y = middle.position
        let length = max((width.position + 28) * amount, 14)
        let rect = CGRect(x: left, y: y - Self.height / 2, width: length, height: Self.height)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        let shape = CGPath(roundedRect: rect, cornerWidth: 7, cornerHeight: 7, transform: nil)
        tag.path = shape
        tag.shadowPath = shape
        let opacity = Float(min(amount * 1.6, 1))
        [tag, text, stitches].forEach { $0.opacity = opacity }
        let size = text.bounds.size
        text.frame = CGRect(x: left + 16, y: (y - size.height / 2).rounded(), width: size.width, height: size.height)
        textMask.frame = CGRect(x: 0, y: 0, width: max(length - 20, 0), height: size.height)
        let thread = CGMutablePath()
        for offset: CGFloat in [6.5, -2, -10.5] {
            thread.move(to: CGPoint(x: left - 8, y: y + offset))
            thread.addLine(to: CGPoint(x: left + 7, y: y + offset + 4))
        }
        stitches.path = thread
        stitches.strokeEnd = min(amount, 1)
        CATransaction.commit()
    }

    private static func image(_ name: String, color: NSColor) -> NSImage {
        let style = NSMutableParagraphStyle()
        style.lineBreakMode = .byTruncatingTail
        let label = NSAttributedString(string: name, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: color, .paragraphStyle: style
        ])
        let size = label.size()
        let fitted = NSSize(width: min(ceil(size.width), maxTextWidth), height: ceil(size.height))
        return NSImage(size: fitted, flipped: false) { rect in
            label.draw(with: rect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
            return true
        }
    }
}
