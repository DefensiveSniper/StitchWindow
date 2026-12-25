import AppKit
import ApplicationServices

/// 跟踪应用窗口位置。
///
/// 系统的 AXMoved 通知在窗口连续移动时不会逐帧送达，因此改为轮询：静止时低频，
/// 检测到移动或鼠标拖动后切到高频。读写都在专用队列上，应用无响应时不会卡住界面。
final class FollowLoop: @unchecked Sendable {
    enum Event: Sendable {
        case zooming(CGRect)
        case moved(CGRect)
        case settled(CGRect)
        case minimized
        case lost
    }

    private static let activeInterval = 1.0 / 120
    private static let idleInterval = 0.2
    private static let settleDelay: TimeInterval = 0.35

    private let queue = DispatchQueue(label: "stitchwindow.follow", qos: .userInteractive)
    private let onEvent: @MainActor (Event) -> Void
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
    private var isPaused = false
    private var needsSettle = false
    private var pendingPosition: CGPoint?
    private var windowNumber: CGWindowID?
    private var transition: WindowZoom?

    init(onEvent: @escaping @MainActor (Event) -> Void) {
        self.onEvent = onEvent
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
            isPaused = false
            pendingPosition = nil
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
            timer?.cancel()
            timer = nil
        }
    }

    func setWindowNumber(_ number: Int) {
        queue.async { [self] in windowNumber = CGWindowID(number) }
    }

    /// 缩放与跟随共用串行队列，避免把自身写入的中间尺寸当作用户调整。
    func zoom(from frame: CGRect, to end: CGRect, animated: Bool) {
        queue.async { [self] in
            guard let target else { return }
            transition = nil
            transition = WindowZoom(window: target, from: frame, to: end, animated: animated)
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

    /// 拖动底板时由底板带动应用，暂停反向跟随。
    func setPaused(_ paused: Bool) {
        queue.async { [self] in
            isPaused = paused
            if !paused {
                needsSettle = true
                lastChange = now
                fastUntil = now + 0.5
                if target != nil { schedule(fast: true) }
            }
        }
    }

    /// 只保留最新位置，应用响应慢时跳过中间帧。
    func move(to point: CGPoint) {
        queue.async { [self] in
            let isScheduled = pendingPosition != nil
            pendingPosition = point
            guard !isScheduled else { return }
            queue.async { [self] in
                guard let point = pendingPosition else { return }
                pendingPosition = nil
                if let target { AX.setPosition(point, of: target) }
            }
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

    private func tick() {
        guard let target, !isPaused else { return }
        if let transition {
            emit(.zooming(transition.advance()))
            if transition.finished {
                self.transition = nil
                lastFrame = nil
            }
            return
        }
        let isDragging = NSEvent.pressedMouseButtons & 1 != 0
        guard let frame = (isDragging ? systemFrame() : nil) ?? AX.frame(target) else {
            emit(.lost)
            self.target = nil
            timer?.cancel()
            timer = nil
            return
        }
        if frame != lastFrame {
            lastFrame = frame
            lastChange = now
            fastUntil = now + 0.5
            needsSettle = true
            if !isFast { schedule(fast: true) }
            emit(.moved(frame))
        } else if needsSettle, now - lastChange > Self.settleDelay, NSEvent.pressedMouseButtons == 0 {
            needsSettle = false
            emit(.settled(frame))
        } else if isFast, now > fastUntil {
            schedule(fast: false)
        }
        if !isFast, AX.bool(target, kAXMinimizedAttribute) {
            emit(.minimized)
        }
    }

    private func systemFrame() -> CGRect? {
        // 仅在平移时取系统位置，避免把台前调度的缩略图当成真实窗口。
        guard let windowNumber else { return nil }
        var id = UnsafeRawPointer(bitPattern: UInt(windowNumber))
        guard let ids = CFArrayCreate(nil, &id, 1, nil),
              let info = (CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]])?.first,
              let bounds = info[kCGWindowBounds as String] as? NSDictionary,
              let frame = CGRect(dictionaryRepresentation: bounds), frame.size == lastFrame?.size else {
            return nil
        }
        return frame
    }

    private func emit(_ event: Event) {
        let source = generation
        DispatchQueue.main.async { [self] in
            MainActor.assumeIsolated {
                if source == currentGeneration { onEvent(event) }
            }
        }
    }
}
