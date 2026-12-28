import CoreGraphics

/// 拖入时光标对应的插入位置，以及侧栏该滚到哪里。
///
/// 只有插入位置没有完整露出时才滚动，刚好露出它就停。滚动后内容从光标下移开，要等光标
/// 再移动一段才重新判断，否则停着不动也会一格接一格滚下去。
public struct DropLanding: Sendable {
    /// 滚动后让相邻的一格露出一截，光标才够得着它。
    private static let peek: CGFloat = 24
    private static let rearm: CGFloat = 14
    /// 越过可见区域这么远就直接落在首尾。
    private static let overshoot: CGFloat = 20

    public let count: Int
    public let rowHeight: CGFloat
    /// 第一格上方的留白。
    public let lead: CGFloat
    public let viewport: CGFloat
    public private(set) var index: Int
    public private(set) var offset: CGFloat
    /// 上次滚动时光标的位置和滚动方向。
    private var scrolled: (y: CGFloat, isForward: Bool)?

    public init(count: Int, rowHeight: CGFloat, lead: CGFloat, viewport: CGFloat, offset: CGFloat) {
        self.count = count
        self.rowHeight = rowHeight
        self.lead = lead
        self.viewport = viewport
        self.offset = offset
        index = count
    }

    /// `y` 从可见区域的顶边算起。
    public mutating func move(to y: CGFloat) {
        let travel = scrolled.map { $0.isForward ? y - $0.y : $0.y - y } ?? Self.rearm
        if travel >= 0, travel < Self.rearm { return }
        var next: Int
        if y < -Self.overshoot {
            next = 0
        } else if y > viewport + Self.overshoot {
            next = count
        } else {
            next = min(max(Int(((y + offset - lead) / rowHeight).rounded(.down)), 0), count)
        }
        if let scrolled, travel < 0 {
            // 往回移时，内容已经滚过了头，光标追上之前保持原位，不能反而继续往前。
            let isBehind = scrolled.isForward ? next > index : next < index
            if isBehind { next = index } else { self.scrolled = nil }
        } else {
            scrolled = nil
        }
        index = next
        let target = revealed(index)
        if target != offset {
            scrolled = (y, target > offset)
            offset = target
        }
    }

    private func revealed(_ index: Int) -> CGFloat {
        let top = lead + CGFloat(index) * rowHeight
        var target = offset
        if top < offset { target = top - Self.peek } else if top + rowHeight > offset + viewport { target = top + rowHeight + Self.peek - viewport }
        // 让出一格后，末尾还有新增按钮。
        let content = lead + CGFloat(count + 2) * rowHeight + 4
        return min(max(target, 0), max(content - viewport, 0))
    }
}
