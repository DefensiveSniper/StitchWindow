import AppKit
import StitchWindowCore

/// 练习用的应用，窗口和图标都由这里画出。
enum PracticeApp: String, CaseIterable {
    case note, music, calendar

    var title: String { [.note: "便签", .music: "音乐", .calendar: "日历"][self] ?? "" }
    var url: URL { URL(fileURLWithPath: "/practice/\(rawValue)") }

    var icon: NSImage {
        switch self {
        case .note: return Self.icon("text.alignleft", 0xFFC04A, 0xEE8E12)
        case .music: return Self.icon("music.note", 0xFF7A9C, 0xDB2F63)
        case .calendar: return Self.icon("calendar", 0x8F9BFF, 0x5661DE)
        }
    }

    /// 与系统图标一样四周留白。
    static func icon(_ symbol: String, _ top: Int, _ bottom: Int) -> NSImage {
        NSImage(size: NSSize(width: 128, height: 128), flipped: false) { rect in
            let shape = NSBezierPath(roundedRect: rect.insetBy(dx: 12, dy: 12), xRadius: 24, yRadius: 24)
            NSGradient(starting: .hex(top), ending: .hex(bottom))?.draw(in: shape, angle: -90)
            NSImage.symbol(symbol, size: 50, color: .white)?.drawCentered(in: rect)
            return true
        }
    }
}

/// 练习窗口的画面，散在桌面上和拼进底板后用的是同一份。
final class PracticeSheet: PlateView {
    static let titleHeight: CGFloat = 38
    let app: PracticeApp
    private let palette: Palette
    private let radius: CGFloat

    init(app: PracticeApp, palette: Palette, radius: CGFloat) {
        self.app = app
        self.palette = palette
        self.radius = radius
        super.init(frame: .zero)
        autoresizingMask = [.width, .height]
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    override func draw(_ dirtyRect: NSRect) {
        NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius).addClip()
        let isNote = app == .note
        (palette.isDark ? NSColor.hex(isNote ? 0x2B2719 : 0x222429) : .hex(isNote ? 0xFFF8E3 : 0xFFFFFF)).setFill()
        bounds.fill()
        (palette.isDark ? NSColor.hex(0x33363D) : .hex(0xF0F2F7)).setFill()
        NSRect(x: 0, y: 0, width: bounds.width, height: Self.titleHeight).fill()
        for (index, color) in [0xFF5F57, 0xFEBC2E, 0x28C840].enumerated() {
            NSColor.hex(color).setFill()
            NSBezierPath(ovalIn: NSRect(x: 14 + CGFloat(index) * 20, y: 13, width: 12, height: 12)).fill()
        }
        write(app.title, size: 13, weight: .semibold, color: palette.text, center: CGPoint(x: bounds.midX, y: Self.titleHeight / 2))
        let body = NSRect(x: 0, y: Self.titleHeight, width: bounds.width, height: bounds.height - Self.titleHeight)
        switch app {
        case .note: drawNote(in: body)
        case .music: drawMusic(in: body)
        case .calendar: drawCalendar(in: body)
        }
    }

    private func text(_ string: String, _ size: CGFloat, _ weight: NSFont.Weight, _ color: NSColor) -> NSAttributedString {
        NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: color])
    }

    private func write(_ string: String, size: CGFloat, weight: NSFont.Weight, color: NSColor, center: CGPoint) {
        let label = text(string, size, weight, color), box = label.size()
        label.draw(at: CGPoint(x: center.x - box.width / 2, y: center.y - box.height / 2))
    }

    private func drawNote(in body: NSRect) {
        let left = body.width * 0.09
        text("周末去露营", 22, .semibold, palette.isDark ? .hex(0xFFD98A) : .hex(0x8A5A00)).draw(at: CGPoint(x: left, y: body.minY + 26))
        for (index, line) in ["带上帐篷和防潮垫", "买两瓶水", "叫上小满"].enumerated() {
            let y = body.minY + 76 + CGFloat(index) * 40
            text(line, 15, .regular, palette.isDark ? .hex(0xE6DCC0) : .hex(0x5B4A22)).draw(at: CGPoint(x: left, y: y))
            palette.text.withAlphaComponent(0.09).setFill()
            NSRect(x: left, y: y + 29, width: body.width - left * 2, height: 1).fill()
        }
    }

    private func drawMusic(in body: NSRect) {
        let side = min(body.width, body.height) * 0.5
        let cover = NSRect(x: body.midX - side / 2, y: body.minY + body.height * 0.1, width: side, height: side)
        NSColor.hex(0xDB3A6E).setFill()
        NSBezierPath(roundedRect: cover, xRadius: 16, yRadius: 16).fill()
        let ring = NSBezierPath(ovalIn: cover.insetBy(dx: side * 0.2, dy: side * 0.2))
        ring.lineWidth = side * 0.1
        NSColor.white.withAlphaComponent(0.34).setStroke()
        ring.stroke()
        NSColor.white.setFill()
        NSBezierPath(ovalIn: cover.insetBy(dx: side * 0.43, dy: side * 0.43)).fill()
        write("夜航", size: 16, weight: .semibold, color: palette.text, center: CGPoint(x: body.midX, y: cover.maxY + 25))
        let track = NSRect(x: body.width * 0.2, y: cover.maxY + 46, width: body.width * 0.6, height: 5)
        palette.text.withAlphaComponent(0.13).setFill()
        NSBezierPath(roundedRect: track, xRadius: 2.5, yRadius: 2.5).fill()
        NSColor.hex(0xF2668F).setFill()
        NSBezierPath(roundedRect: NSRect(x: track.minX, y: track.minY, width: track.width * 0.43, height: 5), xRadius: 2.5, yRadius: 2.5).fill()
        NSImage.symbol("play.fill", size: 17, color: palette.text)?
            .drawCentered(in: NSRect(x: body.midX - 15, y: track.maxY + 12, width: 30, height: 26))
    }

    private func drawCalendar(in body: NSRect) {
        let inset = body.width * 0.08
        text("六月", 22, .semibold, palette.text).draw(at: CGPoint(x: inset, y: body.minY + 22))
        let column = (body.width - inset * 2) / 7
        let row = min(column, (body.height - 110) / 5)
        for (index, day) in ["一", "二", "三", "四", "五", "六", "日"].enumerated() {
            write(day, size: 12, weight: .medium, color: palette.secondaryText, center: CGPoint(x: inset + column * (CGFloat(index) + 0.5), y: body.minY + 76))
        }
        for day in 1...30 {
            let center = CGPoint(
                x: inset + column * (CGFloat((day - 1) % 7) + 0.5), y: body.minY + 98 + row * (CGFloat((day - 1) / 7) + 0.5)
            )
            let isMarked = day == 20
            if isMarked {
                NSColor.hex(0x6672EA).setFill()
                NSBezierPath(ovalIn: NSRect(x: center.x - 14, y: center.y - 14, width: 28, height: 28)).fill()
            }
            write("\(day)", size: 13, weight: isMarked ? .semibold : .regular, color: isMarked ? .white : palette.text, center: center)
        }
    }
}

/// 散在桌面上的练习窗口，拖标题栏移动。
final class PracticeWindow: NSPanel {
    static let size = NSSize(width: 290, height: 312)
    let app: PracticeApp
    /// 参数是屏幕坐标里的指针位置。
    var onDrag: ((PracticeWindow, CGPoint) -> Void)?
    var onDrop: ((PracticeWindow, CGPoint) -> Void)?
    private var grab: CGPoint?
    private var isMoving = false

    init(app: PracticeApp, palette: Palette, origin: CGPoint) {
        self.app = app
        super.init(contentRect: NSRect(origin: origin, size: Self.size), styleMask: [.borderless], backing: .buffered, defer: false)
        title = app.title
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllApplications, .fullScreenNone]
        show(palette)
    }

    func show(_ palette: Palette) { contentView = PracticeSheet(app: app, palette: palette, radius: 12) }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }

    override func sendEvent(_ event: NSEvent) {
        let mouse = NSEvent.mouseLocation
        switch event.type {
        case .leftMouseDown:
            isMoving = false
            orderFrontRegardless()
            let isTitle = event.locationInWindow.y > frame.height - PracticeSheet.titleHeight
            grab = isTitle ? event.locationInWindow : nil
        case .leftMouseDragged:
            guard let grab else { return }
            let origin = CGPoint(x: mouse.x - grab.x, y: mouse.y - grab.y)
            if !isMoving, hypot(origin.x - frame.minX, origin.y - frame.minY) < 4 { return }
            isMoving = true
            setFrameOrigin(origin)
            onDrag?(self, mouse)
        case .leftMouseUp:
            grab = nil
            if isMoving {
                isMoving = false
                onDrop?(self, mouse)
            }
        default: super.sendEvent(event)
        }
    }

    func appear() {
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.16
            animator().alphaValue = 1
        }
    }

    func vanish() {
        ignoresMouseEvents = true
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.14
            animator().alphaValue = 0
        } completionHandler: { [self] in orderOut(nil) }
    }
}

/// 缝在练习窗口标题栏旁的说明。
@MainActor
final class WindowHint {
    private let view = HintView()
    private lazy var panel = DragPanel(view: view)

    func show(_ text: String, for window: NSWindow, palette: Palette) {
        view.set(text, palette: palette)
        let size = view.fitted
        let top = window.screen?.visibleFrame.maxY ?? .greatestFiniteMagnitude
        // 上方放不下时改到窗口下方。
        view.isBelow = window.frame.maxY + size.height > top
        let y = view.isBelow ? window.frame.minY - size.height + 6 : window.frame.maxY - 6
        panel.setFrame(NSRect(x: window.frame.minX + 6, y: y, width: size.width, height: size.height), display: true)
        guard !panel.isVisible || panel.alphaValue < 1 else { return }
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup {
            $0.duration = 0.18
            panel.animator().alphaValue = 1
        }
    }

    func hide() {
        panel.alphaValue = 0
        panel.orderOut(nil)
    }
}

private final class HintView: NSView {
    var isBelow = false { didSet { needsDisplay = true } }
    private var label = NSAttributedString()
    private var palette = Palette.light
    private static let room: CGFloat = 10

    override var isFlipped: Bool { true }

    func set(_ text: String, palette: Palette) {
        self.palette = palette
        label = NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: 13, weight: .medium), .foregroundColor: palette.text
        ])
        needsDisplay = true
    }

    var fitted: NSSize { NSSize(width: ceil(label.size().width) + 32 + Self.room * 2, height: 30 + 14 + Self.room) }

    override func draw(_ dirtyRect: NSRect) {
        let tag = NSRect(x: Self.room, y: isBelow ? 14 : Self.room, width: bounds.width - Self.room * 2, height: 30)
        NSGraphicsContext.saveGraphicsState()
        let shadow = NSShadow()
        shadow.shadowColor = .black.withAlphaComponent(palette.isDark ? 0.45 : 0.18)
        shadow.shadowBlurRadius = 7
        shadow.shadowOffset = NSSize(width: 0, height: -2)
        shadow.set()
        palette.popup.setFill()
        let shape = NSBezierPath(roundedRect: tag, xRadius: 7, yRadius: 7)
        shape.fill()
        NSGraphicsContext.restoreGraphicsState()
        palette.separator.setStroke()
        shape.stroke()
        label.draw(at: CGPoint(x: tag.minX + 16, y: tag.midY - label.size().height / 2))
        let thread = NSBezierPath()
        thread.lineWidth = 2.4
        thread.lineCapStyle = .round
        let edge = isBelow ? tag.minY : tag.maxY
        for index in 0..<3 {
            let x = tag.minX + 20 + CGFloat(index) * 9
            thread.move(to: CGPoint(x: x, y: edge + 7))
            thread.line(to: CGPoint(x: x + 4, y: edge - 7))
        }
        palette.seam.setStroke()
        thread.stroke()
    }
}
