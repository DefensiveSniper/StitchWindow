import AppKit
import ApplicationServices
import StitchWindowCore

/// 接收已加入应用的开窗和换窗通知。周期扫描间隔太长，新窗口会先浮在上面一两秒。
@MainActor
final class WindowWatcher {
    enum Event {
        case created
        /// 焦点或主窗口换到了另一扇。有的应用反复使用隐藏的窗口，显示时没有开窗通知。
        case focused
    }

    private static let names: [(String, Event)] = [
        (kAXWindowCreatedNotification, .created),
        (kAXFocusedWindowChangedNotification, .focused),
        (kAXMainWindowChangedNotification, .focused)
    ]

    private let onEvent: (pid_t, AXRef, Event) -> Void
    private var observers: [pid_t: AXObserver] = [:]

    /// 系统的回调持有本对象的地址，释放前要用空集合调用 `watch` 取消登记。
    init(onEvent: @escaping (pid_t, AXRef, Event) -> Void) {
        self.onEvent = onEvent
    }

    func watch(_ pids: Set<pid_t>) {
        for (pid, observer) in observers where !pids.contains(pid) {
            CFRunLoopRemoveSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
            observers.removeValue(forKey: pid)
        }
        for pid in pids where observers[pid] == nil { observers[pid] = makeObserver(pid) }
    }

    private func makeObserver(_ pid: pid_t) -> AXObserver? {
        var observer: AXObserver?
        let status = AXObserverCreate(pid, { _, element, name, context in
            guard let context else { return }
            var pid: pid_t = 0
            guard AXUIElementGetPid(element, &pid) == .success else { return }
            let ref = AXRef(element: element)
            let name = name as String
            MainActor.assumeIsolated {
                guard let event = WindowWatcher.names.first(where: { $0.0 == name })?.1 else { return }
                Unmanaged<WindowWatcher>.fromOpaque(context).takeUnretainedValue().onEvent(pid, ref, event)
            }
        }, &observer)
        guard status == .success, let observer else { return nil }
        let app = AX.application(pid)
        let context = Unmanaged.passUnretained(self).toOpaque()
        // 应用刚启动时可能还不接受登记，返回空，由下一次扫描重试。
        let added = Self.names.filter { AXObserverAddNotification(observer, app, $0.0 as CFString, context) == .success }
        guard !added.isEmpty else { return nil }
        CFRunLoopAddSource(CFRunLoopGetMain(), AXObserverGetRunLoopSource(observer), .commonModes)
        return observer
    }
}
