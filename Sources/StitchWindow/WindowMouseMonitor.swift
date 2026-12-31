import AppKit
import StitchWindowCore

/// 共用一个鼠标监听，处理托管窗口的标题栏双击和台前调度拖入。
@MainActor
final class WindowMouseMonitor {
    private weak var controller: StitchController?
    private var tap: CFMachPort?
    private var titleClick: TitleClick?
    private var source: StageGrouper.DragSource?
    private var guide: DropGuide?
    private var confirmation: Task<Void, Never>?
    /// 按下最小化按钮时所在的窗口，应用收不到这次点击。
    private var minimizing: Int?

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
                    monitor.consumeMinimize(type, event: event, receiver: receiver) || monitor.consumeZoom(type, event: event, pid: pid, receiver: receiver)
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
        minimizing = nil
        reset()
    }

    /// 应用自己最小化时会离开分组，改为把 StitchWindow 和它一起收进缩略图。
    private func consumeMinimize(_ type: CGEventType, event: CGEvent, receiver: Int) -> Bool {
        guard let controller else { return false }
        if type == .leftMouseDown {
            let isPressed = event.flags.intersection([.maskCommand, .maskShift, .maskAlternate, .maskControl]).isEmpty
                && controller.isMinimizeButton(at: event.location, receiver: receiver)
            minimizing = isPressed ? receiver : nil
            return isPressed
        }
        guard let window = minimizing, type == .leftMouseDragged || type == .leftMouseUp else { return false }
        if type == .leftMouseUp {
            minimizing = nil
            // 和系统按钮一样，移出按钮再松手就不执行。按下已被拦住，抬起事件里的窗口可能还是上一次拖动的，沿用按下时的。
            if controller.isMinimizeButton(at: event.location, receiver: window) {
                DispatchQueue.main.async { [weak controller] in controller?.putAway() }
            }
        }
        return true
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
        guide?.finish()
        guide = nil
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
        let inside = Screens.toAX(host.frame).contains(point)
        if type == .leftMouseDragged {
            if !inside {
                guide?.hide()
            } else if let guide {
                guide.update(point)
            } else if let rail = controller.dropRail,
                      StageGrouper.canDrop(source, at: point, host: host, client: controller.dropClientID) {
                guide = DropGuide(controller: controller, host: host, rail: rail, id: source.app.bundleIdentifier, icon: source.app.icon ?? NSImage())
                guide?.update(point)
            }
            return
        }

        guard type == .leftMouseUp else { return }
        let target = inside ? guide?.target : nil
        let shown = guide
        guide = nil
        reset()
        guard let target, StageGrouper.canDrop(source, at: point, host: host, client: controller.dropClientID) else {
            shown?.finish()
            return
        }
        confirmation = Task { @MainActor [weak controller] in
            // 等系统放好窗口再收起引导，避免露出中间状态。
            let ref = await StageGrouper.droppedWindow(source, host: host)
            shown?.finish(after: ref == nil ? 0 : 0.2)
            guard let ref, !Task.isCancelled, let controller, controller.dropHost === host,
                  let url = source.app.bundleURL else { return }
            var index: Int?
            if case .slot(let place) = target { index = place }
            controller.add(url, dropped: ref, at: index)
        }
    }
}
