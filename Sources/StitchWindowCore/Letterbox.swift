import CoreGraphics

/// 有的窗口锁定宽高比，放不满共用的内容区。它按自己的比例居中，其余部分留白。
public enum Letterbox {
    /// 留白不到这个宽度时，底板直接贴合窗口。按字符格调整大小的终端窗口总会差几点，不需要留白。
    public static let minimumGap: CGFloat = 48

    /// `actual` 是窗口收到 `area` 后实际采用的大小。超出内容区的窗口不能留白，仍由底板贴合它。
    public static func isNeeded(_ actual: CGSize, in area: CGSize) -> Bool {
        let width = area.width - actual.width, height = area.height - actual.height
        return width >= -1 && height >= -1 && max(width, height) > minimumGap
    }

    /// 保持比例，在 `area` 里能放下的最大尺寸。
    public static func scaled(_ size: CGSize, toFit area: CGSize) -> CGSize {
        guard size.width > 0, size.height > 0 else { return area }
        let scale = min(area.width / size.width, area.height / size.height)
        return CGSize(width: min(area.width, (size.width * scale).rounded()), height: min(area.height, (size.height * scale).rounded()))
    }

    public static func hasSameRatio(_ a: CGSize, _ b: CGSize) -> Bool {
        guard a.height > 0, b.height > 0 else { return false }
        // 尺寸取整会带来约一点的误差。
        return abs(a.width - b.width * a.height / b.height) <= 2 || abs(a.height - b.height * a.width / b.width) <= 2
    }

    public static func centered(_ size: CGSize, in area: CGRect) -> CGRect {
        CGRect(origin: CGPoint(x: area.minX + gap(area.width, size.width), y: area.minY + gap(area.height, size.height)), size: size)
    }

    /// 窗口位于 `window` 时内容区的位置，是 `centered` 的逆运算。
    public static func area(_ size: CGSize, around window: CGRect) -> CGRect {
        CGRect(origin: CGPoint(x: window.minX - gap(size.width, window.width), y: window.minY - gap(size.height, window.height)), size: size)
    }

    /// 窗口从 `old` 变到 `new` 后内容区的位置。平移时一起移动，用户拖边框时四周的留白不变。
    /// 应用自己改变大小时内容区不动，之后再重新居中。
    public static func follow(_ area: CGRect, from old: CGRect, to new: CGRect, resizedByUser: Bool) -> CGRect {
        if old.size == new.size { return area.offsetBy(dx: new.minX - old.minX, dy: new.minY - old.minY) }
        guard resizedByUser else { return area }
        return CGRect(x: area.minX + new.minX - old.minX, y: area.minY + new.minY - old.minY,
                      width: area.width + new.width - old.width, height: area.height + new.height - old.height)
    }

    private static func gap(_ outer: CGFloat, _ inner: CGFloat) -> CGFloat { ((outer - inner) / 2).rounded(.down) }
}
