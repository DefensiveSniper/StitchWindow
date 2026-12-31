import AppKit
import ApplicationServices
import StitchWindowCore

/// AXUIElement 是不可变引用，可以跨线程使用。
struct AXRef: @unchecked Sendable {
    let element: AXUIElement
}

/// 辅助功能接口的最小封装。应用卡死时单次调用最多等待 `timeout`，调用方应放在后台队列。
enum AX {
    static let timeout: Float = 0.5

    /// 用户是否已授予辅助功能权限。
    static var isTrusted: Bool { AXIsProcessTrusted() }

    /// 让系统弹出授权提示，并把本应用加进辅助功能列表。
    static func requestTrust() {
        let showPrompt = kAXTrustedCheckOptionPrompt.takeUnretainedValue()
        _ = AXIsProcessTrustedWithOptions([showPrompt: true] as CFDictionary)
    }

    static func openTrustSettings() {
        requestTrust()
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    static func application(_ pid: pid_t) -> AXUIElement {
        let element = AXUIElementCreateApplication(pid)
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    static func value(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var result: CFTypeRef?
        let error = AXUIElementCopyAttributeValue(element, name as CFString, &result)
        return error == .success ? result : nil
    }

    static func string(_ element: AXUIElement, _ attribute: String) -> String? {
        value(element, attribute) as? String
    }

    static func bool(_ element: AXUIElement, _ attribute: String) -> Bool {
        (value(element, attribute) as? NSNumber)?.boolValue ?? false
    }

    static func element(_ owner: AXUIElement, _ attribute: String) -> AXUIElement? {
        guard let item = value(owner, attribute), CFGetTypeID(item) == AXUIElementGetTypeID() else { return nil }
        let element = item as! AXUIElement
        AXUIElementSetMessagingTimeout(element, timeout)
        return element
    }

    static func elements(_ element: AXUIElement, _ attribute: String) -> [AXUIElement] {
        let items = value(element, attribute) as? [AnyObject] ?? []
        return items.compactMap { item in
            CFGetTypeID(item) == AXUIElementGetTypeID() ? (item as! AXUIElement) : nil
        }
    }

    static func frame(_ element: AXUIElement) -> CGRect? {
        guard let position = value(element, kAXPositionAttribute), CFGetTypeID(position) == AXValueGetTypeID(),
              let size = value(element, kAXSizeAttribute), CFGetTypeID(size) == AXValueGetTypeID() else {
            return nil
        }
        var frame = CGRect.zero
        guard AXValueGetValue(position as! AXValue, .cgPoint, &frame.origin),
              AXValueGetValue(size as! AXValue, .cgSize, &frame.size) else {
            return nil
        }
        return frame
    }

    static func setPosition(_ point: CGPoint, of element: AXUIElement) {
        var point = point
        if let value = AXValueCreate(.cgPoint, &point) {
            AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, value)
        }
    }

    static func setSize(_ size: CGSize, of element: AXUIElement) {
        var size = size
        if let value = AXValueCreate(.cgSize, &size) {
            AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, value)
        }
    }

    /// 系统会按当前屏幕限制尺寸，跨屏时需要在改尺寸后再确认一次位置。
    static func setFrame(_ frame: CGRect, of element: AXUIElement) {
        let writer = FrameWriter(element)
        writer.apply(frame)
        if let current = AX.frame(element), current.origin != frame.origin {
            setPosition(frame.origin, of: element)
        }
        // 变窄的同时变高时先改尺寸，窗口还在原来的位置，系统会按屏幕底边截短。到位后再补一次。
        if let current = AX.frame(element), current.width < frame.width - 1 || current.height < frame.height - 1 {
            setSize(frame.size, of: element)
        }
    }

    /// 窗口放进内容区后的位置。`boxed` 是它放不满时自己采用的大小，占满或由底板贴合它时为空。
    struct Placement: Sendable {
        let frame: CGRect
        let boxed: CGSize?
    }

    /// 把窗口放进内容区。它坚持自己的比例时尽量放大并居中。`expected` 是预计的大小，直接采用可以少跳一次。
    /// `isKnown` 表示它在同样大的内容区里得到过这个结果，不用再请求一遍。
    /// 第一次遇到这样的窗口要等约 0.1 秒确认，应在后台队列执行。
    static func place(_ element: AXUIElement, in area: CGRect, expecting expected: CGSize? = nil, isKnown: Bool = false) -> Placement? {
        guard let before = AX.frame(element) else { return nil }
        if expected == nil, before == area { return Placement(frame: area, boxed: nil) }
        if let expected {
            let goal = Letterbox.centered(expected, in: area)
            if before != goal { setFrame(goal, of: element) }
            if var frame = AX.frame(element), frame.isClose(to: goal, within: 1) {
                if !isKnown {
                    // 内容区变小后它也许能占满。仍不接受时大小不变，看不出来。
                    setSize(area.size, of: element)
                    frame = AX.frame(element) ?? frame
                }
                if frame.isClose(to: goal, within: 1) { return Placement(frame: frame, boxed: frame.size) }
            }
        }
        setFrame(area, of: element)
        guard var frame = AX.frame(element) else { return nil }
        // 固定大小的登录窗口等仍由底板贴合它。
        guard frame.size != area.size, isSettable(element, kAXSizeAttribute) else { return Placement(frame: frame, boxed: nil) }
        let best = Letterbox.scaled(frame.size, toFit: area.size)
        if !Letterbox.isNeeded(frame.size, in: area.size) {
            // 只差几点，或者没有超出内容区，都不用再试。
            guard frame.width > area.width + 1 || frame.height > area.height + 1, Letterbox.isNeeded(best, in: area.size) else {
                return Placement(frame: frame, boxed: nil)
            }
            setFrame(Letterbox.centered(best, in: area), of: element)
        } else if best.width > frame.width + 2 || best.height > frame.height + 2 {
            setFrame(Letterbox.centered(best, in: area), of: element)
        }
        // 应用可能稍后才完成调整，大小稳定下来才算它不接受。
        for _ in 0..<3 {
            guard let current = AX.frame(element) else { return nil }
            let goal = Letterbox.centered(current.size, in: area)
            guard Letterbox.isNeeded(current.size, in: area.size) else {
                setFrame(area, of: element)
                return AX.frame(element).map { Placement(frame: $0, boxed: nil) }
            }
            if current.origin != goal.origin { setPosition(goal.origin, of: element) }
            Thread.sleep(forTimeInterval: 0.04)
        }
        guard let final = AX.frame(element) else { return nil }
        frame = final
        return Placement(frame: frame, boxed: Letterbox.isNeeded(frame.size, in: area.size) ? frame.size : nil)
    }

    static func isSettable(_ element: AXUIElement, _ attribute: String) -> Bool {
        var settable: DarwinBoolean = false
        return AXUIElementIsAttributeSettable(element, attribute as CFString, &settable) == .success && settable.boolValue
    }

    static func setBool(_ flag: Bool, _ attribute: String, of element: AXUIElement) {
        AXUIElementSetAttributeValue(element, attribute as CFString, flag ? kCFBooleanTrue : kCFBooleanFalse)
    }

    static func raise(_ element: AXUIElement) {
        AXUIElementPerformAction(element, kAXRaiseAction as CFString)
    }
}

extension AX {
    // 缩略图与原窗口的坐标不同，使用系统窗口编号区分同一进程的多个窗口。
    private static let getWindow = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "_AXUIElementGetWindow").map {
        unsafeBitCast($0, to: (@convention(c) (AXUIElement, UnsafeMutablePointer<CGWindowID>) -> AXError).self)
    }

    static func windowID(_ element: AXUIElement) -> Int? {
        var number: CGWindowID = 0
        guard getWindow?(element, &number) == .success, number != 0 else { return nil }
        return Int(number)
    }
}

extension AX {
    /// 部分应用会分别播放 AX 位置和尺寸动画。仅在写入期间暂停，切换窗口或结束时恢复原值。
    final class FrameWriter {
        private let window: AXUIElement
        private var previous: CGRect?
        private var enhanced: AXUIElement?

        init(_ window: AXUIElement) {
            self.window = window
            previous = AX.frame(window)
            var pid: pid_t = 0
            guard AXUIElementGetPid(window, &pid) == .success else { return }
            let app = AX.application(pid)
            if AX.bool(app, "AXEnhancedUserInterface") {
                AX.setBool(false, "AXEnhancedUserInterface", of: app)
                enhanced = app
            }
        }

        deinit {
            if let enhanced { AX.setBool(true, "AXEnhancedUserInterface", of: enhanced) }
        }

        func apply(_ frame: CGRect) {
            let move = previous?.origin != frame.origin
            let shrink = (previous?.width ?? 0) > frame.width
            if move && !shrink { AX.setPosition(frame.origin, of: window) }
            if previous?.size != frame.size { AX.setSize(frame.size, of: window) }
            if move && shrink { AX.setPosition(frame.origin, of: window) }
            previous = frame
        }
    }
}
