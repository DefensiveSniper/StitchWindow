import AppKit
import os

/// WindowServer 的平移通知只携带窗口编号。回调只唤醒跟随队列，由队列读取最新位置。
enum WindowMotion {
    private typealias Callback = @convention(c) (UInt32, UnsafeRawPointer?, Int, UnsafeRawPointer?) -> Void
    private typealias Register = @convention(c) (Callback, UInt32, UnsafeRawPointer?) -> Int32
    private typealias Request = @convention(c) (Int32, UnsafePointer<CGWindowID>?, Int32) -> Int32
    private typealias Bounds = @convention(c) (Int32, CGWindowID, UnsafeMutablePointer<CGRect>) -> Int32
    private typealias Move = @convention(c) (Int32, CGWindowID, UnsafePointer<CGPoint>) -> Int32
    private static let windowMoved: UInt32 = 806
    private static let connection = symbol("SLSMainConnectionID", as: (@convention(c) () -> Int32).self)?()
    private static let request = symbol("SLSRequestNotificationsForWindows", as: Request.self)
    private static let bounds = symbol("SLSGetWindowBounds", as: Bounds.self)
    private static let move = symbol("SLSMoveWindow", as: Move.self)

    // SkyLight 符号属于系统内部接口，动态解析以免系统变动阻止应用启动。
    private static func symbol<T>(_ name: String, as type: T.Type) -> T? {
        dlsym(UnsafeMutableRawPointer(bitPattern: -2), name).map { unsafeBitCast($0, to: type) }
    }

    // 进程只有一个底板。回调不持有控制器，切换时同时替换窗口编号和唤醒源。
    private static let watch = OSAllocatedUnfairLock<(CGWindowID, DispatchSourceUserDataOr)?>(initialState: nil)
    private static let registered = symbol("SLSRegisterNotifyProc", as: Register.self)?({ _, data, size, _ in
        guard let data, size == MemoryLayout<CGWindowID>.size else { return }
        let id = data.loadUnaligned(as: CGWindowID.self)
        watch.withLock { current in
            if let (number, signal) = current, number == id { signal.or(data: 1) }
        }
    }, windowMoved, nil) == 0

    static func observe(_ number: CGWindowID?, signal: DispatchSourceUserDataOr) {
        guard let connection, let request, registered else { return }
        watch.withLock { $0 = number.map { ($0, signal) } }
        if var number {
            _ = request(connection, &number, 1)
        } else {
            _ = request(connection, nil, 0)
        }
    }

    /// 直接按编号读取几何信息，避免逐帧生成窗口描述列表。
    static func frame(of number: CGWindowID) -> CGRect? {
        if let connection, let bounds {
            var frame = CGRect.zero
            return bounds(connection, number, &frame) == 0 ? frame : nil
        }
        var id = UnsafeRawPointer(bitPattern: UInt(number))
        guard let ids = CFArrayCreate(nil, &id, 1, nil),
              let info = (CGWindowListCreateDescriptionFromArray(ids) as? [[String: Any]])?.first,
              let rect = info[kCGWindowBounds as String] as? NSDictionary else { return nil }
        return CGRect(dictionaryRepresentation: rect)
    }

    /// 只平移本进程的底板。拖动结束后由 AppKit 同步窗口坐标。
    @MainActor static func moveHost(_ panel: HostPanel, to origin: CGPoint) -> Bool {
        guard let connection, let move, let number = CGWindowID(exactly: panel.windowNumber),
              number != 0 else { return false }
        var point = origin
        return move(connection, number, &point) == 0
    }
}
