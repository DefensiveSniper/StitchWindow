import AppKit
import StitchWindowCore

/// 同台时让各块跟着移动或调整大小。每个窗口单独排队，慢的应用不会拖住别人，只写最新位置。
@MainActor
final class PaneMover {
    private enum Change: Sendable {
        case move(AXRef, CGPoint)
        case resize(AXRef, CGRect)
    }

    private final class Pane: @unchecked Sendable {
        let queue = DispatchQueue(label: "stitchwindow.pane", qos: .userInteractive)
        let changes = LatestFrame<Change>()
        // 以下状态只在 queue 上访问。
        var writer: AX.FrameWriter?
        var last: (wanted: CGSize, actual: CGSize)?
    }

    private var panes: [String: Pane] = [:]
    /// 拖动缝线时发现应用不肯再缩小。参数是它停住的尺寸，仍能缩小的方向为零。
    var onLimit: ((String, CGSize) -> Void)?

    func move(_ id: String, window: AXRef, to point: CGPoint) { offer(.move(window, point), to: id) }
    func resize(_ id: String, window: AXRef, to frame: CGRect) { offer(.resize(window, frame), to: id) }

    /// 调整结束，交还应用自己的动画设置。
    func finishResizing() {
        for pane in panes.values {
            pane.queue.async {
                pane.writer = nil
                pane.last = nil
            }
        }
    }

    private func offer(_ change: Change, to id: String) {
        let pane = panes[id] ?? Pane()
        panes[id] = pane
        guard pane.changes.offer(change) else { return }
        pane.queue.async { [weak self] in
            switch pane.changes.take() {
            case .move(let window, let point): AX.setPosition(point, of: window.element)
            case .resize(let window, let frame):
                let writer = pane.writer ?? AX.FrameWriter(window.element)
                pane.writer = writer
                writer.apply(frame)
                guard let actual = AX.frame(window.element)?.size else { return }
                let last = pane.last
                pane.last = (frame.size, actual)
                // 继续缩小而实际尺寸不变，才是到了最小值，排除还没来得及调整的情况。
                func limit(_ size: KeyPath<CGSize, CGFloat>) -> CGFloat {
                    guard let last, actual[keyPath: size] > frame.size[keyPath: size] + 4, last.actual[keyPath: size] == actual[keyPath: size],
                          last.wanted[keyPath: size] > frame.size[keyPath: size] else { return 0 }
                    return actual[keyPath: size]
                }
                let limits = CGSize(width: limit(\.width), height: limit(\.height))
                guard limits != .zero else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { self?.onLimit?(id, limits) } }
            case nil: break
            }
        }
    }
}

/// 拖动侧栏图标时指针所在的位置。
enum DragPlace {
    /// 窗口外面，松手放到桌面。
    case desktop
    /// 内容区，松手后同台。`zone` 以主屏左上角为原点。
    case stage(hint: String, zone: CGRect)
    /// 松手后不做改变。
    case stay
}

extension FocusLayout.Drop.Kind {
    var hint: String {
        switch self {
        case .left: return "放在左边"
        case .right: return "放在右边"
        case .top: return "放在上面"
        case .bottom: return "放在下面"
        case .replace: return "换掉这一块"
        case .swap: return "交换位置"
        }
    }
}

/// 盖在应用窗口上方的落点提示。不接管鼠标。
@MainActor
final class ZoneGuide {
    private let view = NSView()
    private let shape = CAShapeLayer()
    private lazy var panel: DragPanel = {
        let panel = DragPanel(view: view)
        // 图标预览要留在它上面。
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.floating.rawValue - 1)
        return panel
    }()

    init() {
        view.wantsLayer = true
        shape.lineWidth = 2
        shape.lineCap = .round
        shape.lineDashPattern = [9, 7]
        view.layer?.addSublayer(shape)
    }

    func show(_ zone: CGRect, palette: Palette) {
        let frame = Screens.toAppKit(zone)
        guard !panel.isVisible || panel.frame != frame else { return }
        shape.strokeColor = palette.seam.cgColor
        shape.fillColor = palette.seam.withAlphaComponent(0.16).cgColor
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        panel.setFrame(frame, display: false)
        shape.contentsScale = panel.backingScaleFactor
        shape.path = CGPath(
            roundedRect: CGRect(origin: .zero, size: frame.size).insetBy(dx: 6, dy: 6), cornerWidth: 12, cornerHeight: 12, transform: nil
        )
        CATransaction.commit()
        if shape.animation(forKey: "run") == nil, !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion {
            let run = CABasicAnimation(keyPath: "lineDashPhase")
            run.fromValue = 0
            run.toValue = -16
            run.duration = 0.7
            run.repeatCount = .infinity
            shape.add(run, forKey: "run")
        }
        panel.orderFrontRegardless()
    }

    func hide() { panel.orderOut(nil) }
}

enum SeamShape {
    /// 横跨缝隙的三针，和侧栏的缝线一样向右上倾斜。
    static func stitches(in box: CGRect, isVertical: Bool, reach: CGFloat, isFlipped: Bool = false) -> CGPath {
        let path = CGMutablePath(), slant = reach * (isFlipped ? -0.32 : 0.32)
        for step: CGFloat in [-20, 0, 20] {
            let center = CGPoint(x: box.midX + (isVertical ? 0 : step), y: box.midY + (isVertical ? step : 0))
            let along = isVertical ? CGVector(dx: reach, dy: slant) : CGVector(dx: slant, dy: reach)
            path.move(to: CGPoint(x: center.x - along.dx, y: center.y - along.dy))
            path.addLine(to: CGPoint(x: center.x + along.dx, y: center.y + along.dy))
        }
        return path
    }
}
