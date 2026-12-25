import AppKit
import StitchWindowCore

/// 共用一个鼠标监听，处理托管窗口的标题栏双击和台前调度拖入。
@MainActor
final class WindowMouseMonitor {
    private weak var controller: StitchController?
    private var tap: CFMachPort?
    private var titleClick: TitleClick?
    private var source: StageGrouper.DragSource?
    private var overlay: NSPanel?
    private var confirmation: Task<Void, Never>?

    init(controller: StitchController) {
        self.controller = controller
    }

    func start() {
        guard tap == nil else { return }
        let mask = [CGEventType.leftMouseDown, .leftMouseDragged, .leftMouseUp]
            .reduce(CGEventMask(0)) { $0 | (1 << $1.rawValue) }
        // 监听挂在主线程。回调内只检查缓存，跨进程命中测试在两次点击之间异步完成。
        tap = CGEvent.tapCreate(
            tap: .cgAnnotatedSessionEventTap, place: .tailAppendEventTap,
            options: .defaultTap, eventsOfInterest: mask,
            callback: { _, type, event, context in
                guard let context else { return Unmanaged.passUnretained(event) }
                let monitor = Unmanaged<WindowMouseMonitor>.fromOpaque(context).takeUnretainedValue()
                let point = event.location
                let receiver = Int(event.getIntegerValueField(.mouseEventWindowUnderMousePointer))
                let pid = pid_t(truncatingIfNeeded: event.getIntegerValueField(.eventTargetUnixProcessID))
                let taken = MainActor.assumeIsolated {
                    monitor.consumeZoom(type, event: event, pid: pid, receiver: receiver)
                }
                if taken { return nil }
                DispatchQueue.main.async { [weak monitor] in
                    monitor?.handle(type, point: point, receiver: receiver, pid: pid)
                }
                return Unmanaged.passUnretained(event)
            }, userInfo: Unmanaged.passUnretained(self).toOpaque()
        )
        if let tap {
            let runLoopSource = CFMachPortCreateRunLoopSource(nil, tap, 0)
            CFRunLoopAddSource(CFRunLoopGetMain(), runLoopSource, .commonModes)
        }
    }

    func stop() {
        if let tap { CFMachPortInvalidate(tap) }
        tap = nil
        titleClick = nil
        reset()
    }

    private func consumeZoom(_ type: CGEventType, event: CGEvent, pid: pid_t, receiver: Int) -> Bool {
        guard let controller else { return false }
        if type == .leftMouseDragged {
            if titleClick?.paired == true { return true }
            titleClick = nil
            return false
        }
        if type == .leftMouseUp {
            guard let click = titleClick, click.paired else { return false }
            titleClick = nil
            if click.matches(pid: pid, receiver: receiver, point: event.location) {
                DispatchQueue.main.async { [weak controller] in controller?.toggleZoom(window: click.ref) }
            }
            return true
        }
        guard type == .leftMouseDown else { return false }
        let first = titleClick
        titleClick = nil
        guard receiver > 0, event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]).isEmpty,
              let ref = controller.titleCandidate(pid: pid, point: event.location) else { return false }
        switch event.getIntegerValueField(.mouseEventClickState) {
        case 1:
            titleClick = TitleClick(pid: pid, receiver: receiver, point: event.location, ref: ref)
        case 2:
            guard let first, first.verified, CFEqual(first.ref.element, ref.element),
                  first.matches(pid: pid, receiver: receiver, point: event.location) else { return false }
            // 自绘标题栏可能按两次按下的间隔自行缩放，确认命中后成对接管第二次按下与抬起。
            first.paired = true
            titleClick = first
            return true
        default: break
        }
        return false
    }

    private func reset() {
        confirmation?.cancel()
        confirmation = nil
        overlay?.orderOut(nil)
        overlay = nil
        source = nil
    }

    private func handle(_ type: CGEventType, point: CGPoint, receiver: Int, pid: pid_t) {
        guard let tap, let controller else { return }
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            titleClick = nil
            reset()
            CGEvent.tapEnable(tap: tap, enable: true)
            return
        }
        guard controller.stageEnabled else { return reset() }
        if type == .leftMouseDown {
            reset()
            guard pid != getpid(), receiver > 0, let host = controller.dropHost,
                  let process = NSRunningApplication(processIdentifier: pid),
                  process.bundleIdentifier == "com.apple.WindowManager" ||
                    (process.activationPolicy == .regular && process.bundleURL != nil && receiver != controller.dropClientID),
                  let item = StageGrouper.dragSource(receiver: receiver, process: process, point: point, host: host),
                  item.app.bundleIdentifier != nil else { return }
            source = item
            return
        }
        guard let source else { return }
        guard let host = controller.dropHost, !source.app.isTerminated else { return reset() }
        let content = Metrics.layout.client(in: Screens.toAX(host.frame))
        let inside = content.contains(point)
        if type == .leftMouseDragged {
            if !inside {
                overlay?.orderOut(nil)
            } else if overlay?.isVisible != true,
                      StageGrouper.canDrop(source, at: point, host: host, client: controller.dropClientID) {
                let panel = overlay ?? DragPanel(view: StageDropView(app: source.app, palette: .current(controller.preferences.theme)))
                panel.setFrame(Screens.toAppKit(content), display: true)
                panel.orderFrontRegardless()
                overlay = panel
            }
            return
        }

        guard type == .leftMouseUp else { return }
        let accept = inside && overlay?.isVisible == true
        reset()
        guard accept, StageGrouper.canDrop(source, at: point, host: host, client: controller.dropClientID) else { return }
        confirmation = Task { @MainActor [weak controller] in
            guard let ref = await StageGrouper.droppedWindow(source, host: host),
                  !Task.isCancelled, let controller, controller.dropHost === host,
                  let url = source.app.bundleURL else { return }
            controller.add(url, dropped: ref)
        }
    }
}

private final class StageDropView: NSView {
    private let palette: Palette

    init(app: NSRunningApplication, palette: Palette) {
        self.palette = palette
        super.init(frame: .zero)
        let icon = NSImageView()
        icon.image = app.icon
        icon.imageScaling = .scaleProportionallyUpOrDown
        let title = NSTextField(labelWithString: "松开以加入 StitchWindow")
        title.font = .systemFont(ofSize: 19, weight: .semibold)
        title.textColor = palette.text
        let note = NSTextField(labelWithString: "将「" + (app.localizedName ?? "此应用") + "」添加到侧栏")
        note.font = .systemFont(ofSize: 13)
        note.lineBreakMode = .byTruncatingMiddle
        note.textColor = palette.secondaryText
        let stack = NSStackView(views: [icon, title, note])
        stack.orientation = .vertical
        stack.alignment = .centerX
        stack.spacing = 6
        stack.setCustomSpacing(14, after: icon)
        stack.edgeInsets = NSEdgeInsets(top: 24, left: 0, bottom: 26, right: 0)
        stack.wantsLayer = true
        stack.layer?.backgroundColor = palette.surface.cgColor
        stack.layer?.cornerCurve = .continuous
        stack.layer?.cornerRadius = 22
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            icon.widthAnchor.constraint(equalToConstant: 56), icon.heightAnchor.constraint(equalTo: icon.widthAnchor),
            stack.widthAnchor.constraint(equalToConstant: 288),
            note.widthAnchor.constraint(lessThanOrEqualToConstant: 248),
            stack.centerXAnchor.constraint(equalTo: centerXAnchor), stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError() }

    override func draw(_ dirtyRect: NSRect) {
        palette.backdrop.withAlphaComponent(0.78).setFill()
        NSBezierPath(roundedRect: bounds, xRadius: 14, yRadius: 14).fill()
        let border = NSBezierPath(roundedRect: bounds.insetBy(dx: 10, dy: 10), xRadius: 12, yRadius: 12)
        border.lineWidth = 2
        border.setLineDash([7, 5], count: 2, phase: 0)
        palette.accent.setStroke()
        border.stroke()
    }
}
