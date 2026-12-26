import AppKit
import ApplicationServices
import StitchWindowCore

/// 一个正在运行的应用。`window` 为空表示没有可用窗口。
struct AppSnapshot: Sendable {
    let bundleID: String
    let pid: pid_t
    let window: AppWindow?
}

struct AppWindow: Sendable {
    var ref: AXRef
    let frame: CGRect
    let isMinimized: Bool
    let number: Int?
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
                && $0.processIdentifier != ProcessInfo.processInfo.processIdentifier
        }
    }

    /// 包含跨进程调用，应在后台队列执行。
    static func snapshots(of targets: [Target]) -> [AppSnapshot] {
        targets.map { AppSnapshot(bundleID: $0.bundleID, pid: $0.pid, window: window(of: $0)) }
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

    private static func window(of target: Target) -> AppWindow? {
        let app = AX.application(target.pid)
        let windows = AX.elements(app, kAXWindowsAttribute).filter(isHostable)
        let main = AX.value(app, kAXMainWindowAttribute)
        let chosen = windows.first { element in target.current.map { CFEqual($0.element, element) } ?? false }
            ?? windows.first { element in main.map { CFEqual($0, element) } ?? false }
            ?? windows.first
            // 应用被隐藏时窗口列表为空，但之前取得的窗口仍可读写。
            ?? target.current?.element
        guard let element = chosen, let frame = AX.frame(element) else { return nil }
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
            // 状态栏面板也会出现在 AXWindows 中，只有其他可托管窗口会与主窗口争用分组。
            isSingleStandardWindow: windows.count == 1 && CFEqual(windows[0], element)
                && AX.string(element, kAXSubroleAttribute) == kAXStandardWindowSubrole
        )
    }
}
