import AppKit

/// 随屏幕刷新反复回调，直到 `stop()`。
@MainActor
final class FrameClock: NSObject {
    /// 参数是距上一帧的秒数。
    private let onFrame: (TimeInterval) -> Void
    private weak var view: NSView?
    private var invalidate: (() -> Void)?
    private var last: TimeInterval = 0

    init(view: NSView, onFrame: @escaping (TimeInterval) -> Void) {
        self.view = view
        self.onFrame = onFrame
    }

    var isRunning: Bool { invalidate != nil }

    func start() {
        guard !isRunning, let view else { return }
        last = CACurrentMediaTime()
        if #available(macOS 14.0, *) {
            let link = view.displayLink(target: self, selector: #selector(tick))
            link.add(to: .main, forMode: .common)
            invalidate = { link.invalidate() }
        } else {
            let timer = Timer(timeInterval: 1.0 / 60, target: self, selector: #selector(tick), userInfo: nil, repeats: true)
            RunLoop.main.add(timer, forMode: .common)
            invalidate = { timer.invalidate() }
        }
    }

    func stop() {
        invalidate?()
        invalidate = nil
    }

    @objc private func tick() {
        let now = CACurrentMediaTime()
        let elapsed = now - last
        last = now
        onFrame(elapsed)
    }
}
