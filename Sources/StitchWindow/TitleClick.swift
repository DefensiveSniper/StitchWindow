import AppKit
import StitchWindowCore

/// 只接管已确认的标题栏空白处。辅助功能查询未完成时保留应用原本的双击。
@MainActor
final class TitleClick {
    let ref: AXRef
    private let pid: pid_t
    private let receiver: Int
    private let point: CGPoint
    private(set) var verified = false
    var paired = false

    init(pid: pid_t, receiver: Int, point: CGPoint, ref: AXRef) {
        self.ref = ref
        self.pid = pid
        self.receiver = receiver
        self.point = point
        Task { [weak self] in
            let accepted = await Task.detached(priority: .userInitiated) {
                Self.isTitleBar(ref.element, pid: pid, receiver: receiver, point: point)
            }.value
            self?.verified = accepted
        }
    }

    func matches(pid: pid_t, receiver: Int, point: CGPoint) -> Bool {
        self.pid == pid && self.receiver == receiver && hypot(point.x - self.point.x, point.y - self.point.y) <= 4
    }

    private nonisolated static func isTitleBar(_ window: AXUIElement, pid: pid_t, receiver: Int, point: CGPoint) -> Bool {
        let defaults = UserDefaults.standard
        if let action = defaults.string(forKey: "AppleActionOnDoubleClick") {
            guard action == "Maximize" || action == "Fill" else { return false }
        } else if defaults.bool(forKey: "AppleMiniaturizeOnDoubleClick") { return false }

        guard AX.windowID(window) == receiver, !AX.bool(window, "AXFullScreen"),
              let frame = AX.frame(window), frame.contains(point),
              let button = AX.value(window, kAXZoomButtonAttribute),
              CFGetTypeID(button) == AXUIElementGetTypeID() else { return false }
        let zoom = button as! AXUIElement
        guard AX.bool(zoom, kAXEnabledAttribute), let bounds = AX.frame(zoom),
              point.x > bounds.maxX + 4, point.y >= frame.minY + 4,
              point.y - frame.minY < 2 * (bounds.midY - frame.minY) else { return false }

        var hit: AXUIElement?
        let status = AXUIElementCopyElementAtPosition(AX.application(pid), Float(point.x), Float(point.y), &hit)
        if status == .notImplemented {
            // 只公开三个窗口按钮的应用，限于按钮同高的标题栏中央。
            guard (bounds.minY...bounds.maxY).contains(point.y), abs(point.x - frame.midX) < frame.width / 4 else { return false }
            let roles = AX.elements(window, kAXChildrenAttribute).map { AX.string($0, kAXSubroleAttribute) ?? "" }
            return roles.count == 3 && Set(roles) == ["AXCloseButton", "AXMinimizeButton", "AXFullScreenButton"]
        }
        guard status == .success, let hit else { return false }
        if CFEqual(hit, window) { return true }
        guard let owner = AX.value(hit, kAXWindowAttribute), CFEqual(owner, window) else { return false }
        if let title = AX.value(window, kAXTitleUIElementAttribute), CFEqual(hit, title) { return true }
        // 自绘标题栏可能返回覆盖整个窗口的根容器。保留尺寸较小的标签、按钮和文本控件。
        switch AX.string(hit, kAXRoleAttribute) {
        case kAXToolbarRole: return true
        case kAXGroupRole, kAXScrollAreaRole: return AX.frame(hit)?.isClose(to: frame, within: 1) == true
        default: return false
        }
    }
}
