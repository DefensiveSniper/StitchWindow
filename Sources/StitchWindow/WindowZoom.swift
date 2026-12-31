import AppKit

/// 由跟随队列逐帧推进，按实际经过的时间取样，慢窗口直接跳过过期帧。
final class WindowZoom {
    private let start: CGRect
    private let end: CGRect
    /// 窗口放不满时，内容区和它各自变化，底板跟随内容区。
    private let content: (from: CGRect, to: CGRect)
    private let writer: AX.FrameWriter
    private let began: TimeInterval
    private let duration: TimeInterval
    private(set) var finished = false

    init(window: AXUIElement, from start: CGRect, to end: CGRect, content: (from: CGRect, to: CGRect), animated: Bool) {
        self.start = start
        self.end = end
        self.content = content
        duration = animated ? 0.22 : 0
        writer = AX.FrameWriter(window)
        began = CACurrentMediaTime()
    }

    /// 写入窗口的下一帧，返回内容区此时的位置。
    func advance() -> CGRect {
        let t = duration > 0 ? min(1, (CACurrentMediaTime() - began) / duration) : 1
        guard t < 1 else {
            writer.apply(end)
            finished = true
            return content.to
        }
        let progress = t * t * (3 - 2 * t)
        func step(_ a: CGFloat, _ b: CGFloat) -> CGFloat { (a + (b - a) * progress).rounded() }
        func between(_ a: CGRect, _ b: CGRect) -> CGRect {
            CGRect(x: step(a.minX, b.minX), y: step(a.minY, b.minY), width: step(a.width, b.width), height: step(a.height, b.height))
        }
        writer.apply(between(start, end))
        return between(content.from, content.to)
    }
}
