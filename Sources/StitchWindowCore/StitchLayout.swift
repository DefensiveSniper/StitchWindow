import CoreGraphics

/// 底板与应用窗口的相对位置：左侧留出侧栏，其余三边露出等宽的外框。
public struct StitchLayout: Equatable, Sendable {
    public let railWidth: CGFloat
    public let margin: CGFloat

    public init(railWidth: CGFloat, margin: CGFloat) {
        self.railWidth = railWidth
        self.margin = margin
    }

    /// 应用窗口位于 `client` 时底板的位置。
    public func host(around client: CGRect) -> CGRect {
        CGRect(
            x: client.minX - railWidth,
            y: client.minY - margin,
            width: client.width + railWidth + margin,
            height: client.height + margin * 2
        )
    }

    /// 底板位于 `host` 时应用窗口的位置，是 `host(around:)` 的逆运算。
    public func client(in host: CGRect) -> CGRect {
        CGRect(
            x: host.minX + railWidth,
            y: host.minY + margin,
            width: host.width - railWidth - margin,
            height: host.height - margin * 2
        )
    }

    /// 让底板连同应用窗口完整落在 `area` 内：优先平移，放不下时才缩小应用窗口。
    public func fit(_ client: CGRect, in area: CGRect) -> CGRect {
        self.client(in: host(around: client).moved(into: area))
    }

    /// 放大时给侧栏和边框留出空间。启动时已铺满且没有还原记录，使用居中的常规窗口。
    public func toggleZoom(_ frame: CGRect, in area: CGRect, restoring previous: inout CGRect?) -> CGRect {
        let maximum = client(in: area)
        guard frame.isClose(to: maximum, within: 2) else {
            previous = frame
            return maximum
        }
        let normal = previous ?? client(in: area.insetBy(dx: (area.width / 10).rounded(), dy: (area.height / 10).rounded()))
        previous = nil
        return fit(normal, in: area)
    }
}

public extension CGRect {
    /// 在两种屏幕坐标之间转换：AppKit 从主屏左下角向上量，辅助功能接口从左上角向下量。
    /// 两个方向是同一个公式，再转换一次就回到原值。
    func flipped(primaryHeight: CGFloat) -> CGRect {
        offsetBy(dx: 0, dy: primaryHeight - maxY - minY)
    }

    /// 平移到 `area` 里面；某一边比 `area` 长时，把那一边缩到等长。
    func moved(into area: CGRect) -> CGRect {
        guard !area.isEmpty else { return self }
        func place(_ start: CGFloat, _ length: CGFloat, _ low: CGFloat, _ high: CGFloat) -> (CGFloat, CGFloat) {
            guard length < high - low else { return (low, high - low) }
            if start < low { return (low, length) }
            return (start + length > high ? high - length : start, length)
        }
        let (x, newWidth) = place(minX, width, area.minX, area.maxX)
        let (y, newHeight) = place(minY, height, area.minY, area.maxY)
        return CGRect(x: x, y: y, width: newWidth, height: newHeight)
    }

    /// 四条边都相差不超过 `distance`。
    func isClose(to other: CGRect, within distance: CGFloat) -> Bool {
        let edges = [(minX, other.minX), (minY, other.minY), (maxX, other.maxX), (maxY, other.maxY)]
        return edges.allSatisfy { abs($0 - $1) <= distance }
    }
}
