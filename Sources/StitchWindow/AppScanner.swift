import AppKit
import ApplicationServices
import StitchWindowCore

/// 一个正在运行的应用。`window` 为空表示没有可用窗口。
struct AppSnapshot: Sendable {
    let bundleID: String
    let pid: pid_t
    let window: AppWindow?
    /// 这个应用所有可以切换的窗口，包含 `window`。
    var windows: [AppWindow] = []

    func choosing(_ number: Int) -> AppSnapshot? {
        guard let window = windows.first(where: { $0.number == number }) else { return nil }
        return AppSnapshot(bundleID: bundleID, pid: pid, window: window, windows: windows)
    }
}

struct AppWindow: Sendable {
    var ref: AXRef
    let frame: CGRect
    let isMinimized: Bool
    let number: Int?
    /// 只在应用有多扇窗口时读取。
    var title = ""
    let minimizeButton: AXRef?
    let isSingleStandardWindow: Bool

    /// 隐藏时窗口引用可能失效，标题栏控件仍可指向原窗口。只接受隐藏前的系统窗口编号。
    func windowWhileHidden() -> AXUIElement? {
        guard let number, let minimizeButton, let window = AX.element(minimizeButton.element, kAXWindowAttribute),
              AX.windowID(window) == number else { return nil }
        return window
    }
}

enum AppScanner {
    struct Target: Sendable {
        let bundleID: String
        let pid: pid_t
        /// 正在拼接的窗口，只要还在就继续使用，不因应用打开新窗口而改变。
        let current: AXRef?
    }

    /// 可以加入的应用：有 Dock 图标、且不是本应用。
    static func runningApps() -> [NSRunningApplication] {
        NSWorkspace.shared.runningApplications.filter {
            !$0.isTerminated && $0.activationPolicy == .regular && $0.bundleIdentifier != nil
                // 每个 StitchWindow 窗口是一个进程，都不能互相加入。
                && $0.bundleIdentifier != Bundle.main.bundleIdentifier
                && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
    }

    /// 一组应用共用的窗口位置。优先取大小也一致的窗口，登录窗口等位置不算数。
    static func windowOrigin(of apps: [NSRunningApplication], size: CGSize?) -> CGPoint? {
        var fallback: CGPoint?
        for app in apps {
            for window in AX.elements(AX.application(app.processIdentifier), kAXWindowsAttribute) where isHostable(window) {
                guard let frame = AX.frame(window) else { continue }
                if let size, abs(frame.width - size.width) < 4, abs(frame.height - size.height) < 4 { return frame.origin }
                fallback = fallback ?? frame.origin
            }
        }
        return fallback
    }

    /// 包含跨进程调用，应在后台队列执行。
    static func snapshots(of targets: [Target]) -> [AppSnapshot] {
        targets.map(snapshot)
    }

    /// 按应用标识匹配，避免同名应用或路径别名导致角标错位。
    static func dockBadges(for ids: Set<String>) -> [String: String] {
        guard !ids.isEmpty, let dock = NSRunningApplication.runningApplications(
            withBundleIdentifier: "com.apple.dock"
        ).first else { return [:] }
        let lists = AX.elements(AX.application(dock.processIdentifier), kAXChildrenAttribute)
        var badges: [String: String] = [:]
        for item in lists.flatMap({ AX.elements($0, kAXChildrenAttribute) }) {
            guard let url = AX.value(item, kAXURLAttribute) as? URL, url.pathExtension == "app",
                  let id = Bundle(url: url)?.bundleIdentifier, ids.contains(id),
                  let count = HostedApp.badgeCount(AX.string(item, "AXStatusLabel")) else { continue }
            badges[id] = count
        }
        return badges
    }

    private static func isResizable(_ element: AXUIElement) -> Bool {
        var resizable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, kAXSizeAttribute as CFString, &resizable) == .success
            && resizable.boolValue
    }

    /// 部分应用把可调整大小的主窗口标为对话框，排除模态提示和浮动工具窗。
    static func isHostable(_ element: AXUIElement) -> Bool {
        switch AX.string(element, kAXSubroleAttribute) {
        case kAXStandardWindowSubrole: return true
        case kAXDialogSubrole:
            return AX.bool(element, kAXMainAttribute) && !AX.bool(element, kAXModalAttribute)
                && AX.value(element, kAXMinimizeButtonAttribute) != nil && isResizable(element)
        default: return false
        }
    }

    /// 对话框类型的窗口只有主窗口能通过 `isHostable`，切到同应用的另一扇后它就不再是主窗口，仍要留在列表里。
    private static func isListable(_ element: AXUIElement) -> Bool {
        isHostable(element) || (AX.string(element, kAXSubroleAttribute) == kAXDialogSubrole
            && !AX.bool(element, kAXModalAttribute)
            && AX.value(element, kAXMinimizeButtonAttribute) != nil && isResizable(element))
    }

    /// 新开的窗口能否直接收进来：普通窗口、可以调整大小、不是模态提示。
    /// 登录、提示和文件选择等固定尺寸或没有最小化按钮的窗口保持浮动。
    static func adoptable(_ element: AXUIElement) -> AppWindow? {
        guard isListable(element), isResizable(element), !AX.bool(element, kAXModalAttribute),
              !AX.bool(element, "AXFullScreen"),
              let button = AX.element(element, kAXMinimizeButtonAttribute), AX.bool(button, kAXEnabledAttribute),
              var window = describe(element, isSingle: false), window.number != nil, !window.isMinimized else { return nil }
        window.title = AX.string(element, kAXTitleAttribute) ?? ""
        return window
    }

    private static func snapshot(of target: Target) -> AppSnapshot {
        let app = AX.application(target.pid)
        let listed = AX.elements(app, kAXWindowsAttribute).filter(isListable)
        let window = chosenWindow(of: target, app: app, listed: listed)
        let others = listed.filter { element in window.map { !CFEqual($0.ref.element, element) } ?? true }
            .compactMap { describe($0, isSingle: false) }.filter { $0.number != nil }
        var all = [window].compactMap { $0 } + others
        if all.count > 1 {
            for index in all.indices { all[index].title = AX.string(all[index].ref.element, kAXTitleAttribute) ?? "" }
        }
        return AppSnapshot(bundleID: target.bundleID, pid: target.pid, window: window, windows: all)
    }

    private static func chosenWindow(of target: Target, app: AXUIElement, listed: [AXUIElement]) -> AppWindow? {
        let windows = listed.filter(isHostable)
        let main = AX.value(app, kAXMainWindowAttribute)
        let chosen = listed.first { element in target.current.map { CFEqual($0.element, element) } ?? false }
            ?? windows.first { element in main.map { CFEqual($0, element) } ?? false }
            ?? windows.first
            // 应用被隐藏时窗口列表为空，但之前取得的窗口仍可读写。
            ?? target.current?.element
        guard let element = chosen else { return nil }
        // 状态栏面板也会出现在 AXWindows 中，只有其他可托管窗口会与主窗口争用分组。
        return describe(element, isSingle: windows.count == 1 && CFEqual(windows[0], element)
            && AX.string(element, kAXSubroleAttribute) == kAXStandardWindowSubrole)
    }

    private static func describe(_ element: AXUIElement, isSingle: Bool) -> AppWindow? {
        guard let frame = AX.frame(element) else { return nil }
        // 固定尺寸的小窗无法容纳拼接布局，避免登录提示等窗口被反复放大。
        guard (frame.width >= Metrics.minClient.width && frame.height >= Metrics.minClient.height)
            || isResizable(element) else { return nil }
        AXUIElementSetMessagingTimeout(element, AX.timeout)
        return AppWindow(
            ref: AXRef(element: element),
            frame: frame,
            isMinimized: AX.bool(element, kAXMinimizedAttribute),
            number: AX.windowID(element),
            minimizeButton: AX.element(element, kAXMinimizeButtonAttribute).map(AXRef.init),
            isSingleStandardWindow: isSingle
        )
    }
}
