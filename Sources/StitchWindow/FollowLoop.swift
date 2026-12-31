import AppKit
import ApplicationServices
import StitchWindowCore

/// 平移通知与定时采样共用串行队列，窗口尺寸和拖动结束位置以辅助功能接口为准。
final class FollowLoop: @unchecked Sendable {
    enum Event: Sendable {
        case zooming(CGRect)
        case moved(CGRect, dragging: Bool)
        case settled(CGRect)
        case minimized
        case lost
    }

    private static let activeInterval = 1.0 / 120
    private static let idleInterval = 0.2
    private static let settleDelay: TimeInterval = 0.35

    private let queue = DispatchQueue(label: "stitchwindow.follow", qos: .userInteractive)
    private let onEvent: @MainActor (Event) -> Void
    private let motion: DispatchSourceUserDataOr
    private let frames = LatestFrame<(Int, Event)>()
    /// 主线程上的当前代次。切换应用后，旧窗口残留的事件据此丢弃。
    @MainActor private var currentGeneration = 0

    // 以下状态只在 queue 上访问。
    private var timer: DispatchSourceTimer?
    private var target: AXUIElement?
    private var generation = 0
    private var lastFrame: CGRect?
    private var lastChange: TimeInterval = 0
    private var fastUntil: TimeInterval = 0
    private var isFast = false
    private var needsSettle = false
    private var isTranslating = false
    private var windowNumber: CGWindowID? {
        didSet {
            if oldValue != windowNumber { WindowMotion.observe(windowNumber, signal: motion) }
        }
    }
    private var transition: WindowZoom?

    init(onEvent: @escaping @MainActor (Event) -> Void) {
        self.onEvent = onEvent
        motion = DispatchSource.makeUserDataOrSource(queue: queue)
        motion.setEventHandler { [weak self] in self?.tick(motionOnly: true) }
        motion.activate()
    }

    @MainActor func start(_ ref: AXRef) {
        currentGeneration += 1
        let next = currentGeneration
        queue.async { [self] in
            generation = next
            transition = nil
            target = ref.element
            lastFrame = nil
            needsSettle = false
            isTranslating = false
            windowNumber = nil
            schedule(fast: true)
            fastUntil = now + 0.5
        }
    }

    @MainActor func stop() {
        currentGeneration += 1
        queue.async { [self] in
            transition = nil
            target = nil
            windowNumber = nil
            timer?.cancel()
            timer = nil
        }
    }

    func setWindowNumber(_ number: Int) {
        queue.async { [self] in windowNumber = CGWindowID(number) }
    }

    /// 缩放与跟随共用串行队列，避免把自身写入的中间尺寸当作用户调整。
    func zoom(from frame: CGRect, to end: CGRect, content: (from: CGRect, to: CGRect), animated: Bool) {
        queue.async { [self] in
            guard let target else { return }
            transition = nil
            transition = WindowZoom(window: target, from: frame, to: end, content: content, animated: animated)
            if !isFast { schedule(fast: true) }
        }
    }

    /// 鼠标按下或拖动时提前进入高频。
    func boost() {
        queue.async { [self] in
            guard target != nil else { return }
            fastUntil = max(fastUntil, now + 0.5)
            if !isFast { schedule(fast: true) }
        }
    }

    private var now: TimeInterval { ProcessInfo.processInfo.systemUptime }

    private func schedule(fast: Bool) {
        timer?.cancel()
        isFast = fast
        let source = DispatchSource.makeTimerSource(queue: queue)
        let interval = fast ? Self.activeInterval : Self.idleInterval
        source.schedule(deadline: .now(), repeating: interval, leeway: .milliseconds(fast ? 0 : 50))
        source.setEventHandler { [weak self] in self?.tick() }
        source.resume()
        timer = source
    }

    private func tick(motionOnly: Bool = false) {
        guard let target else { return }
        if let transition {
            guard !motionOnly else { return }
            emit(.zooming(transition.advance()))
            if transition.finished {
                self.transition = nil
                lastFrame = nil
            }
            return
        }
        let buttons = NSEvent.pressedMouseButtons
        let translation = buttons & 1 != 0 ? systemFrame() : nil
        if motionOnly, translation == nil { return }
        guard let frame = translation ?? AX.frame(target) else {
            emit(.lost)
            self.target = nil
            windowNumber = nil
            timer?.cancel()
            timer = nil
            return
        }
        // 松手时即使坐标相同，也要让 AppKit 接管底板的最终位置。
        if frame != lastFrame || (isTranslating && translation == nil) {
            isTranslating = translation != nil
            lastFrame = frame
            lastChange = now
            fastUntil = now + 0.5
            needsSettle = true
            if !isFast { schedule(fast: true) }
            emit(.moved(frame, dragging: isTranslating))
        } else if needsSettle, now - lastChange > Self.settleDelay, buttons == 0 {
            needsSettle = false
            emit(.settled(frame))
        } else if isFast, now > fastUntil, !isTranslating {
            schedule(fast: false)
        }
        if !isFast, buttons == 0, AX.bool(target, kAXMinimizedAttribute) {
            emit(.minimized)
        }
    }

    private func systemFrame() -> CGRect? {
        // 仅在平移时取系统位置，避免把台前调度的缩略图当成真实窗口。
        guard let windowNumber, let frame = WindowMotion.frame(of: windowNumber),
              frame.size == lastFrame?.size else { return nil }
        return frame
    }

    private func emit(_ event: Event) {
        let source = generation
        switch event {
        case .moved, .zooming:
            guard frames.offer((source, event)) else { return }
            DispatchQueue.main.async { [self] in
                guard let (generation, frame) = frames.take(), generation == currentGeneration else { return }
                onEvent(frame)
            }
        case .settled, .minimized, .lost:
            DispatchQueue.main.async { [self] in
                if source == currentGeneration { onEvent(event) }
            }
        }
    }
}
