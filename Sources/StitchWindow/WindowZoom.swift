import AppKit

/// 由跟随队列逐帧推进，按实际经过的时间取样，慢窗口直接跳过过期帧。
final class WindowZoom {
    private let start: CGRect
    private let end: CGRect
    private let writer: AX.FrameWriter
    private let began: TimeInterval
    private let duration: TimeInterval
    private(set) var finished = false

    init(window: AXUIElement, from start: CGRect, to end: CGRect, animated: Bool) {
        self.start = start
        self.end = end
        duration = animated ? 0.22 : 0
        writer = AX.FrameWriter(window)
        began = CACurrentMediaTime()
    }

    func advance() -> CGRect {
        let t = duration > 0 ? min(1, (CACurrentMediaTime() - began) / duration) : 1
        guard t < 1 else {
            writer.apply(end)
            finished = true
            return end
        }
        let progress = t * t * (3 - 2 * t)
        func step(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * progress).rounded() }
        let frame = CGRect(x: step(start.minX, end.minX), y: step(start.minY, end.minY),
                           width: step(start.width, end.width), height: step(start.height, end.height))
        writer.apply(frame)
        return frame
    }
}
