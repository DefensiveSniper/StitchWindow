import CoreGraphics

/// 多个应用同台时的排列：左右两列，每列一到两个，最多四个。
public struct FocusLayout: Equatable, Sendable {
    public static let gap: CGFloat = 12
    /// 每一块至少保留的尺寸，应用自己的最小尺寸更大时以应用为准。屏幕放不下时才会更小。
    public static let floor = CGSize(width: 480, height: 320)

    /// 从左到右，每列从上到下。
    public private(set) var columns: [[String]]
    /// 左列占的比例。
    public private(set) var split: CGFloat = 0.5
    /// 各列上面一块占的比例。
    public private(set) var across: [CGFloat] = [0.5, 0.5]

    public init(_ id: String) { columns = [[id]] }

    init?(columns: [[String]], split: CGFloat, across: [CGFloat]) {
        let ids = columns.flatMap { $0 }
        guard columns.count == 2, columns.allSatisfy({ (1...2).contains($0.count) }), Set(ids).count == ids.count,
              across.count == 2, ([split] + across).allSatisfy({ $0 > 0 && $0 < 1 }) else { return nil }
        self.columns = columns
        self.split = split
        self.across = across
    }

    public var ids: [String] { columns.flatMap { $0 } }
    public var isShared: Bool { ids.count > 1 }

    private func place(of id: String) -> (column: Int, row: Int)? {
        for (column, rows) in columns.enumerated() {
            if let row = rows.firstIndex(of: id) { return (column, row) }
        }
        return nil
    }

    // MARK: - 增减

    public mutating func remove(_ id: String) {
        guard let place = place(of: id), isShared else { return }
        columns[place.column].remove(at: place.row)
        guard columns[place.column].isEmpty else { return }
        columns.remove(at: place.column)
        across.remove(at: place.column)
        across.append(0.5)
        // 剩下的一列有两个时改成左右排。
        if let rows = columns.first, rows.count == 2 { columns = rows.map { [$0] } }
    }

    public mutating func replace(_ old: String, with new: String) {
        guard let place = place(of: old), !ids.contains(new) else { return }
        columns[place.column][place.row] = new
    }

    private mutating func swap(_ a: String, _ b: String) {
        guard let first = place(of: a), let second = place(of: b) else { return }
        columns[first.column][first.row] = b
        columns[second.column][second.row] = a
    }

    // MARK: - 落点

    /// 图标拖到内容区上时的结果。
    public struct Drop: Equatable, Sendable {
        public enum Kind: Equatable, Sendable { case left, right, top, bottom, replace, swap }
        public let kind: Kind
        public let layout: FocusLayout
        /// 落点提示的范围。
        public let zone: CGRect
    }

    public func drop(_ id: String, at point: CGPoint, in area: CGRect) -> Drop? {
        guard area.contains(point) else { return nil }
        var next = self
        guard isShared else {
            guard ids != [id] else { return nil }
            let isLeft = point.x < area.midX
            next.columns = isLeft ? [[id]] + columns : columns + [[id]]
            return next.frames(in: area)[id].map { Drop(kind: isLeft ? .left : .right, layout: next, zone: $0) }
        }
        let frames = frames(in: area)
        // 落在缝隙里时取最近的一块。
        guard let target = frames.min(by: { $0.value.distance(to: point) < $1.value.distance(to: point) }),
              target.key != id, let place = place(of: target.key) else { return nil }
        if ids.contains(id) {
            next.swap(id, target.key)
            return Drop(kind: .swap, layout: next, zone: target.value)
        }
        guard columns[place.column].count == 1 else {
            next.replace(target.key, with: id)
            return Drop(kind: .replace, layout: next, zone: target.value)
        }
        let isTop = point.y < target.value.midY
        next.columns[place.column].insert(id, at: isTop ? 0 : 1)
        return next.frames(in: area)[id].map { Drop(kind: isTop ? .top : .bottom, layout: next, zone: $0) }
    }

    // MARK: - 位置

    /// 给定各应用的最小尺寸，按比例分配。放不下时返回的块会超出 `area`，由调用方先用 `minimum` 检查。
    public func frames(in area: CGRect, minimums: [String: CGSize] = [:]) -> [String: CGRect] {
        guard columns.count == 2 else {
            return columns.first?.first.map { [$0: area] } ?? [:]
        }
        let minimums = limits(minimums, in: area)
        let widths = columns.map { rows in rows.map { minimums[$0]?.width ?? 0 }.max() ?? 0 }
        let left = Self.first(area.width, split, widths[0], widths[1])
        var frames: [String: CGRect] = [:]
        for (column, rows) in columns.enumerated() {
            let x = column == 0 ? area.minX : area.minX + left + Self.gap
            let width = column == 0 ? left : area.width - left - Self.gap
            guard rows.count == 2 else {
                frames[rows[0]] = CGRect(x: x, y: area.minY, width: width, height: area.height)
                continue
            }
            let top = Self.first(area.height, across[column], minimums[rows[0]]?.height ?? 0, minimums[rows[1]]?.height ?? 0)
            frames[rows[0]] = CGRect(x: x, y: area.minY, width: width, height: top)
            frames[rows[1]] = CGRect(x: x, y: area.minY + top + Self.gap, width: width, height: area.height - top - Self.gap)
        }
        return frames
    }

    /// 前一块的长度。两边都不小于各自的最小值。
    private static func first(_ total: CGFloat, _ ratio: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
        let room = total - gap
        return max(min((room * ratio).rounded(), room - high), low)
    }

    /// 内容区不应小于这个尺寸。
    public func smallest(_ minimums: [String: CGSize] = [:]) -> CGSize { minimum(floored(minimums)) }

    private func floored(_ minimums: [String: CGSize]) -> [String: CGSize] {
        Dictionary(uniqueKeysWithValues: ids.map { id in
            let own = minimums[id] ?? .zero
            return (id, CGSize(width: max(own.width, Self.floor.width), height: max(own.height, Self.floor.height)))
        })
    }

    private func limits(_ minimums: [String: CGSize], in area: CGRect) -> [String: CGSize] {
        let limits = floored(minimums), size = minimum(limits)
        return size.width <= area.width && size.height <= area.height ? limits : minimums
    }

    /// 所有应用都放得下所需的内容区大小。
    public func minimum(_ minimums: [String: CGSize]) -> CGSize {
        let columns = columns.map { rows in
            CGSize(
                width: rows.map { minimums[$0]?.width ?? 0 }.max() ?? 0,
                height: rows.map { minimums[$0]?.height ?? 0 }.reduce(0, +) + CGFloat(rows.count - 1) * Self.gap
            )
        }
        return CGSize(
            width: columns.map(\.width).reduce(0, +) + CGFloat(columns.count - 1) * Self.gap,
            height: columns.map(\.height).max() ?? 0
        )
    }

    // MARK: - 缝

    public enum Seam: Hashable, Sendable {
        case split
        /// 某一列上下两块之间。
        case across(Int)
    }

    public func seams(in area: CGRect, minimums: [String: CGSize] = [:]) -> [Seam: CGRect] {
        guard columns.count == 2 else { return [:] }
        let frames = frames(in: area, minimums: minimums)
        var seams: [Seam: CGRect] = [:]
        if let left = frames[columns[0][0]] {
            seams[.split] = CGRect(x: left.maxX, y: area.minY, width: Self.gap, height: area.height)
        }
        for (column, rows) in columns.enumerated() where rows.count == 2 {
            guard let top = frames[rows[0]] else { continue }
            seams[.across(column)] = CGRect(x: top.minX, y: top.maxY, width: top.width, height: Self.gap)
        }
        return seams
    }

    /// 把缝的中线移到 `point`，两边都不小于最小尺寸。
    public mutating func move(_ seam: Seam, to point: CGPoint, in area: CGRect, minimums: [String: CGSize] = [:]) {
        guard columns.count == 2 else { return }
        let minimums = limits(minimums, in: area)
        func ratio(_ position: CGFloat, _ total: CGFloat, _ low: CGFloat, _ high: CGFloat) -> CGFloat {
            let room = total - Self.gap
            guard room > low + high else { return low / max(low + high, 1) }
            return min(max(position - Self.gap / 2, low), room - high) / room
        }
        switch seam {
        case .split:
            let widths = columns.map { rows in rows.map { minimums[$0]?.width ?? 0 }.max() ?? 0 }
            split = ratio(point.x - area.minX, area.width, widths[0], widths[1])
        case .across(let column):
            let heights = columns[column].map { minimums[$0]?.height ?? 0 }
            guard heights.count == 2 else { return }
            across[column] = ratio(point.y - area.minY, area.height, heights[0], heights[1])
        }
    }

    // MARK: - 拖动边框

    /// 按下的位置能调整什么：缝，或整个内容区靠外的边。
    public struct Grip: Equatable, Sendable {
        public var split = false
        public var across: Int?
        public var left = false, right = false, top = false, bottom = false
        public init() {}
    }

    /// 应用边框内侧多宽算在边框上。系统自己的调整区域也有这么宽，拐角处更大。
    private static let reach: CGFloat = 5
    private static let corner: CGFloat = 11

    public func grip(at point: CGPoint, in area: CGRect, minimums: [String: CGSize] = [:]) -> Grip? {
        guard columns.count == 2, area.insetBy(dx: -Self.reach, dy: -Self.reach).contains(point),
              let pane = frames(in: area, minimums: minimums).min(by: { $0.value.distance(to: point) < $1.value.distance(to: point) }),
              let place = place(of: pane.key) else { return nil }
        let frame = pane.value, isOutside = !frame.contains(point)
        let atLeft = abs(point.x - frame.minX) < abs(point.x - frame.maxX), atTop = abs(point.y - frame.minY) < abs(point.y - frame.maxY)
        let x = min(abs(point.x - frame.minX), abs(point.x - frame.maxX)), y = min(abs(point.y - frame.minY), abs(point.y - frame.maxY))
        // 缝隙里的点离最近的一块不超过半个缝宽。
        let limit = x <= Self.corner && y <= Self.corner ? Self.corner : isOutside ? Self.gap / 2 + 1 : Self.reach
        var grip = Grip()
        if x <= limit {
            if atLeft == (place.column == 1) { grip.split = true } else if atLeft { grip.left = true } else { grip.right = true }
        }
        if y <= limit {
            if columns[place.column].count == 2, atTop == (place.row == 1) { grip.across = place.column }
            else if atTop { grip.top = true } else { grip.bottom = true }
        }
        return grip == Grip() ? nil : grip
    }

    /// 从按下时的排列和位置算起，拖动 `delta` 之后的结果。内容区不超出 `limit`，也不小于各块的下限。
    public func pulled(
        _ grip: Grip, by delta: CGVector, in area: CGRect, limit: CGRect, minimums: [String: CGSize] = [:]
    ) -> (layout: FocusLayout, area: CGRect) {
        var next = self
        let seams = seams(in: area, minimums: minimums)
        if grip.split, let rect = seams[.split] {
            next.move(.split, to: CGPoint(x: rect.midX + delta.dx, y: 0), in: area, minimums: minimums)
        }
        if let column = grip.across, let rect = seams[.across(column)] {
            next.move(.across(column), to: CGPoint(x: 0, y: rect.midY + delta.dy), in: area, minimums: minimums)
        }
        let least = smallest(minimums), width = min(least.width, area.width), height = min(least.height, area.height)
        var left = area.minX, right = area.maxX, top = area.minY, bottom = area.maxY
        if grip.left { left = min(max(left + delta.dx, min(limit.minX, left)), right - width) }
        if grip.right { right = max(min(right + delta.dx, max(limit.maxX, right)), left + width) }
        if grip.top { top = min(max(top + delta.dy, min(limit.minY, top)), bottom - height) }
        if grip.bottom { bottom = max(min(bottom + delta.dy, max(limit.maxY, bottom)), top + height) }
        return (next, CGRect(x: left, y: top, width: right - left, height: bottom - top))
    }

    /// 用户直接拖窗口边缘改了某一块的大小：靠外的边改变整个内容区，靠里的边改变比例。
    public mutating func adopt(_ frame: CGRect, for id: String, in area: CGRect) -> CGRect {
        guard columns.count == 2, let place = place(of: id) else { return frame }
        var left = area.minX, right = area.maxX, top = area.minY, bottom = area.maxY
        let hasTwo = columns[place.column].count == 2
        if place.column == 0 { left = frame.minX } else { right = frame.maxX }
        if !hasTwo || place.row == 0 { top = frame.minY }
        if !hasTwo || place.row == 1 { bottom = frame.maxY }
        let next = CGRect(x: left, y: top, width: right - left, height: bottom - top)
        let half = Self.gap / 2
        move(.split, to: CGPoint(x: place.column == 0 ? frame.maxX + half : frame.minX - half, y: 0), in: next)
        if hasTwo {
            move(.across(place.column), to: CGPoint(x: 0, y: place.row == 0 ? frame.maxY + half : frame.minY - half), in: next)
        }
        return next
    }
}

extension FocusLayout: Codable {
    private enum Key: String, CodingKey { case columns, split, across }

    public init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: Key.self)
        let layout = FocusLayout(
            columns: try fields.decode([[String]].self, forKey: .columns),
            split: try fields.decode(CGFloat.self, forKey: .split),
            across: try fields.decode([CGFloat].self, forKey: .across)
        )
        guard let layout else {
            throw DecodingError.dataCorruptedError(forKey: .columns, in: fields, debugDescription: "invalid layout")
        }
        self = layout
    }

    public func encode(to encoder: Encoder) throws {
        var fields = encoder.container(keyedBy: Key.self)
        try fields.encode(columns, forKey: .columns)
        try fields.encode(split, forKey: .split)
        try fields.encode(across, forKey: .across)
    }
}

private extension CGRect {
    func distance(to point: CGPoint) -> CGFloat {
        hypot(max(minX - point.x, 0, point.x - maxX), max(minY - point.y, 0, point.y - maxY))
    }
}
