import CoreGraphics
import Foundation

/// 拖动排序时各项的位置，以“格”为单位：第 `n` 项静止时位于 `n`。
///
/// 其他项由两部分合成：被拖的一项越过时，让到它空出来的那一格；同时始终被它向外推开，
/// 离得越近推得越远。两部分都随拖动距离连续变化，来回拖也不会跳。
public struct DragReorder: Equatable, Sendable {
    /// 被拖的是第几项。
    public let source: Int
    /// 参与排序的项数。排在它们后面的内容（如新增按钮）只会被推开，不会让位。
    public let count: Int

    /// 最远能推开多少格，以及在多远处推得最多。
    private static let pushStrength = 0.18
    private static let pushReach = 0.6

    public init(source: Int, count: Int) {
        self.source = source
        self.count = count
    }

    /// 限制在列表范围内的拖动距离。
    public func limited(_ travel: CGFloat) -> CGFloat {
        min(max(travel, -CGFloat(source)), CGFloat(count - 1 - source))
    }

    /// 留出横向容差，沿侧栏拖到首尾时仍按排序处理。
    public static func detaches(pointerX: CGFloat, railWidth: CGFloat) -> Bool {
        pointerX < -16 || pointerX > railWidth + 16
    }

    /// 此刻松手会落在第几项。
    public func destination(travel: CGFloat) -> Int {
        source + Int(limited(travel).rounded())
    }

    /// 被拖的一项移动了 `travel` 格时，第 `index` 项应在的位置。
    public func position(of index: Int, travel: CGFloat, detaching: Bool = false) -> CGFloat {
        // 横向拖出时连同末尾的新增按钮一起补位，拖回时仍按原顺序排序。
        if detaching { return CGFloat(index > source ? index - 1 : index) }
        let dragged = CGFloat(source) + travel
        guard index != source else { return dragged }

        var place = CGFloat(index)
        if index < count {
            // 被拖的一项从相邻格走进这一格的进度。
            let steps = CGFloat(index - source)
            let progress = steps > 0 ? travel - steps + 1 : steps + 1 - travel
            place -= Self.ease((progress - 0.25) * 2) * (steps > 0 ? 1 : -1)
        }
        let distance = (place - dragged) / Self.pushReach
        return place + Self.pushStrength * 2 * distance / (1 + distance * distance)
    }

    private static func ease(_ value: CGFloat) -> CGFloat {
        let x = min(max(value, 0), 1)
        return x * x * (3 - 2 * x)
    }
}

/// 一维弹簧，目标随时可以改变，速度保持连续。
public struct Spring: Equatable, Sendable {
    public var position: CGFloat
    public var velocity: CGFloat = 0

    private static let stiffness: CGFloat = 420
    private static let damping: CGFloat = 28
    private static let step: CGFloat = 1.0 / 240

    public init(position: CGFloat) {
        self.position = position
    }

    public mutating func advance(to target: CGFloat, by time: CGFloat) {
        // 卡顿后不补算整段时间，避免一次跳得太远。
        var remaining = min(time, 0.05)
        while remaining > 0 {
            let slice = min(remaining, Self.step)
            velocity += ((target - position) * Self.stiffness - velocity * Self.damping) * slice
            position += velocity * slice
            remaining -= slice
        }
    }

    public func isResting(at target: CGFloat) -> Bool {
        abs(target - position) < 0.1 && abs(velocity) < 2
    }
}
