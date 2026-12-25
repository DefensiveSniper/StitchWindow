import CoreGraphics

/// 拖放使用同一屏幕坐标系，窗口大小及指针位置均以点为单位。
public enum WindowDrag {
    /// 只接收跟随指针平移的窗口，排除调整大小、选取文字和拖动窗口内的内容。
    public static func moved(from start: CGRect, to current: CGRect, pointer: CGPoint, pressed: CGPoint) -> Bool {
        let dx = current.minX - start.minX, dy = current.minY - start.minY
        let px = pointer.x - pressed.x, py = pointer.y - pressed.y
        let distance = hypot(dx, dy), travel = hypot(px, py)
        guard distance > 5, travel > 5, abs(start.width - current.width) <= 1,
              abs(start.height - current.height) <= 1 else { return false }
        // 系统开始移动前会消耗一段鼠标行程，窗口位置也可能落后一帧。核对移动方向。
        return dx * px + dy * py >= 0.9 * distance * travel
    }

    /// 以标题栏中点对齐松手位置，靠近屏幕边缘时保持窗口可见。
    public static func desktopOrigin(at point: CGPoint, size: CGSize, visible: CGRect) -> CGPoint {
        CGRect(x: point.x - size.width / 2, y: point.y - 20, width: size.width, height: size.height)
            .moved(into: visible).origin
    }
}
