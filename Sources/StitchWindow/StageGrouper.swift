import AppKit
import ApplicationServices
import StitchWindowCore

/// 使用台前调度的真实窗口编号核对分组，所有输入只发给目标进程。
@MainActor
enum StageGrouper {
    static var enabled: Bool {
        CFPreferencesGetAppBooleanValue("GloballyEnabled" as CFString, "com.apple.WindowManager" as CFString, nil)
    }

    private struct Window {
        let id: Int
        let pid: pid_t
        let frame: CGRect
    }

    private struct Strip {
        let pid: pid_t
        let lists: [AXUIElement]
        var buttons: [AXUIElement] { lists.flatMap { AX.elements($0, kAXChildrenAttribute) } }

        init?() {
            guard let manager = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.WindowManager")
                .first(where: { !$0.isTerminated }) else { return nil }
            pid = manager.processIdentifier
            lists = AX.elements(AX.application(pid), kAXChildrenAttribute)
                .filter { AX.string($0, "AXIdentifier") == "sm.space" }
                .flatMap { AX.elements($0, kAXChildrenAttribute) }
                .filter { AX.string($0, "AXIdentifier") == "sm.strip" }
        }

        func button(for id: Int, within permitted: Set<Int>) -> AXUIElement? {
            buttons.first {
                guard let ids = AX.value($0, "AXWindowsIDs") as? [Int] else { return false }
                return ids.contains(id) && ids.allSatisfy(permitted.contains)
            }
        }

        /// 包含这个窗口的缩略图里的全部窗口，从前到后。
        func pile(of id: Int) -> [Int] {
            buttons.lazy.compactMap { AX.value($0, "AXWindowsIDs") as? [Int] }.first { $0.contains(id) } ?? []
        }
    }

    private static func windows() -> [Window] {
        let options: CGWindowListOption = [.optionOnScreenOnly, .excludeDesktopElements]
        let rows = CGWindowListCopyWindowInfo(options, 0) as? [[String: Any]] ?? []
        return rows.compactMap { row in
            guard row[kCGWindowLayer as String] as? Int == 0,
                  let pid = row[kCGWindowOwnerPID as String] as? pid_t,
                  let id = row[kCGWindowNumber as String] as? Int,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary,
                  let frame = CGRect(dictionaryRepresentation: bounds) else { return nil }
            return Window(id: id, pid: pid, frame: frame)
        }
    }

    private static func onStage(_ host: NSPanel, in windows: [Window]) -> Bool {
        windows.contains { $0.id == host.windowNumber && $0.frame.isClose(to: Screens.toAX(host.frame), within: 4) }
    }

    static func isOnStage(_ host: NSPanel) -> Bool { host.isVisible && onStage(host, in: windows()) }

    /// 这些应用里正在台前的一个。缩略图也算在屏幕上，但比能加入的窗口小得多。
    static func stagedApp(among pids: Set<pid_t>) -> pid_t? {
        windows().first {
            pids.contains($0.pid) && $0.frame.width >= Metrics.minClient.width && $0.frame.height >= Metrics.minClient.height
        }?.pid
    }

    /// 激活底板所在分组里的应用，等整组来到台前。
    static func bringForward(_ host: NSPanel, with item: Member) async {
        guard await activate(item.app, window: item.window, current: { true }) else { return }
        for _ in 0..<30 where !isOnStage(host) {
            guard !Task.isCancelled, enabled else { return }
            try? await Task.sleep(nanoseconds: 45_000_000)
        }
    }

    /// 应用留在台前，把停在缩略图里的底板拉到它下面。
    static func pull(_ host: NSPanel, under item: Member) async -> Bool {
        // 底板只能加进前台应用所在的分组。
        guard await activate(item.app, window: item.window, current: { true }) else { return false }
        var previous: [Window] = []
        var isClicked = false
        for _ in 0..<100 {
            guard !Task.isCancelled, enabled, !item.app.isTerminated else { return false }
            let list = windows()
            if isClicked {
                // 飞入途中就排到下面，不遮住应用。
                host.order(.below, relativeTo: item.id)
                if onStage(host, in: list) { return true }
            } else {
                isClicked = await joinNext([(host.windowNumber, getpid())], in: list, previous: previous, permitted: [host.windowNumber])
            }
            previous = list
            try? await Task.sleep(nanoseconds: 16_000_000)
        }
        return false
    }

    /// 新窗口的底板刚显示时，缩略图列表会暂时清空。等底板到位、目标窗口也能找到，才能判断它是否收在缩略图里。
    static func present(_ host: NSPanel, with item: Member) async {
        if !onStage(host, in: windows()) { host.orderFrontRegardless() }
        for _ in 0..<64 {
            let list = windows()
            if onStage(host, in: list) {
                // 隐藏着的应用不会出现在缩略图里，恢复显示后再找。
                if item.app.isHidden { return }
                if Strip()?.buttons.contains(where: { (AX.value($0, "AXWindowsIDs") as? [Int])?.contains(item.id) == true }) == true { return }
                if let member = list.first(where: { $0.id == item.id }), let frame = AX.frame(item.window),
                   member.frame.isClose(to: frame, within: 4) { return }
            }
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard !Task.isCancelled, enabled else { return }
        }
    }

    /// 移来的窗口排在原来那组缩略图的后面时，点按会拉走前面的应用。先把它收成单独的缩略图。
    /// 返回是否收起过。
    static func separate(_ item: Member) async -> Bool {
        guard let first = Strip()?.pile(of: item.id).first, first != item.id else { return false }
        AX.setBool(true, kAXMinimizedAttribute, of: item.window)
        for _ in 0..<24 {
            try? await Task.sleep(nanoseconds: 45_000_000)
            guard !Task.isCancelled, enabled else { return true }
            if Strip()?.button(for: item.id, within: [item.id]) != nil { return true }
        }
        return true
    }

    struct Presentation {
        let client: Int?
        /// 同一位置最靠前的窗口。应用自己换了窗口时与 `client` 不同。
        let top: Int?
        let host: Bool

        /// 缩略图中只能有原组成员。切换到隐藏的应用时，底板可能还和上一窗口在一起。
        @MainActor func isSplit(clientPID: pid_t, hostID: Int, front: pid_t?, grouped: [pid_t: Int], own: Set<Int>, scope: Set<Int>) -> Bool {
            guard let clientID = grouped[clientPID] else { return false }
            if host, client == nil, front == getpid() {
                return Strip()?.button(for: clientID, within: own.union([clientID])) != nil
            }
            if !host, client == clientID, front == clientPID {
                return Strip()?.button(for: hostID, within: scope.union([hostID])) != nil
            }
            return false
        }
    }

    /// 在同一份系统窗口列表中核对底板与应用，排除调度中心缩放后的预览。
    /// `stack` 是叠在后面的窗口，和当前窗口大小不同时按内容区 `area` 辨认。
    static func presentation(pid: pid_t, number: Int?, frame: CGRect, host: NSPanel, area: CGRect? = nil, stack: Set<Int> = []) -> Presentation {
        let list = windows()
        // 同一应用的几扇窗口叠在同一位置，刚切换时最前面的可能还是上一扇，先按编号找。
        let matches = list.filter { $0.pid == pid && $0.frame.isClose(to: frame, within: 4) }
        let client = matches.first { $0.id == number } ?? matches.first
        let top = list.first { window in
            guard window.pid == pid else { return false }
            if window.frame.isClose(to: frame, within: 4) { return true }
            // 台前调度的缩略图也在屏幕上，两边都很小。锁定比例的窗口可能只有一边较小。
            return stack.contains(window.id) && (window.frame.width >= Metrics.minClient.width || window.frame.height >= Metrics.minClient.height)
                && area?.insetBy(dx: -4, dy: -4).contains(window.frame) == true
        }
        return Presentation(client: client?.id, top: top?.id, host: onStage(host, in: list))
    }

    /// 底板在台前时按原尺寸核对同台成员。切到别组时保留最近确认过的记录。
    static func members(with host: NSPanel, candidates: [AppSnapshot]) -> [pid_t: Int]? {
        let list = windows()
        guard onStage(host, in: list) else { return nil }
        var result: [pid_t: Int] = [:]
        for snapshot in candidates {
            guard let window = snapshot.window,
                  let id = AX.windowID(window.ref.element),
                  let member = list.first(where: { $0.id == id && $0.pid == snapshot.pid }),
                  member.frame.isClose(to: window.frame, within: 4)
                    || AX.frame(window.ref.element)?.isClose(to: member.frame, within: 4) == true else { continue }
            result[snapshot.pid] = id
        }
        return result
    }

    /// 这些窗口里当前显示在屏幕上的，以及各自的位置。只按编号查询，可以频繁调用。
    static func onScreen(_ ids: Set<Int>) -> [Int: CGRect] {
        var numbers = ids.map { UnsafeRawPointer(bitPattern: UInt($0)) }
        guard !numbers.isEmpty, let list = CFArrayCreate(nil, &numbers, numbers.count, nil),
              let rows = CGWindowListCreateDescriptionFromArray(list) as? [[String: Any]] else { return [:] }
        return rows.reduce(into: [:]) { result, row in
            guard row[kCGWindowIsOnscreen as String] as? Bool == true, let id = row[kCGWindowNumber as String] as? Int,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary else { return }
            result[id] = CGRect(dictionaryRepresentation: bounds)
        }
    }

    /// 应用现有的普通窗口，隐藏着的也包括在内。
    static func windowIDs(of pid: pid_t) -> Set<Int> {
        let rows = CGWindowListCopyWindowInfo([.excludeDesktopElements], 0) as? [[String: Any]] ?? []
        return Set(rows.compactMap { row in
            guard row[kCGWindowOwnerPID as String] as? pid_t == pid, row[kCGWindowLayer as String] as? Int == 0,
                  let bounds = row[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: bounds),
                  frame.width >= 200, frame.height >= 80 else { return nil }
            return row[kCGWindowNumber as String] as? Int
        })
    }

    /// 把台前的整组收进缩略图，露出桌面。
    static func showDesktop() -> Bool {
        guard let manager = NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.WindowManager").first else { return false }
        return AXUIElementPerformAction(AX.application(manager.processIdentifier), "AXShowDesktop" as CFString) == .success
    }

    /// 缩略图之间的间隙及靠屏幕边缘的留白也属于移出区域。
    static func stripAreas() -> [CGRect] {
        guard enabled, let strip = Strip() else { return [] }
        return strip.lists.compactMap { item in
            guard let frame = AX.frame(item), !frame.isEmpty else { return nil }
            return Screens.toAppKit(frame).insetBy(dx: -16, dy: -16)
        }
    }

    struct DragSource {
        enum Origin {
            case thumbnail(overlay: Int)
            case desktop(frame: CGRect, press: CGPoint)
        }
        let origin: Origin
        let app: NSRunningApplication
        let id: Int
    }

    /// 系统缩略图由 WindowManager 代收事件，独立窗口直接使用按下时的窗口编号。
    static func dragSource(receiver: Int, process: NSRunningApplication, point: CGPoint, host: NSPanel) -> DragSource? {
        let list = windows()
        guard onStage(host, in: list),
              let overlay = list.first(where: { $0.id == receiver && $0.pid == process.processIdentifier }),
              overlay.frame.contains(point) else { return nil }
        if process.bundleIdentifier != "com.apple.WindowManager" {
            return DragSource(origin: .desktop(frame: overlay.frame, press: point), app: process, id: receiver)
        }
        guard let strip = Strip(), strip.pid == process.processIdentifier else { return nil }
        let ids = Set(strip.buttons.flatMap { AX.value($0, "AXWindowsIDs") as? [Int] ?? [] })
        let matches = list.filter { $0.frame == overlay.frame && ids.contains($0.id) }
        guard matches.count == 1, let member = matches.first, member.pid != getpid(),
              let app = NSRunningApplication(processIdentifier: member.pid), app.bundleIdentifier != Bundle.main.bundleIdentifier,
              app.activationPolicy == .regular, app.bundleURL != nil else { return nil }
        return DragSource(origin: .thumbnail(overlay: receiver), app: app, id: member.id)
    }

    /// 只接受落在当前页面上的拖放。排除被拖窗口及系统覆盖层，保留其他窗口的遮挡。
    static func canDrop(_ source: DragSource, at point: CGPoint, host: NSPanel, client: Int?) -> Bool {
        let list = windows()
        guard onStage(host, in: list), !source.app.isTerminated else { return false }
        let overlay: Int?
        switch source.origin {
        case .thumbnail(let number): overlay = number
        case .desktop(let start, let press):
            guard let current = list.first(where: { $0.id == source.id && $0.pid == source.app.processIdentifier }),
                  WindowDrag.moved(from: start, to: current.frame, pointer: point, pressed: press) else { return false }
            // 拖动独立窗口时系统也会临时盖上一层同尺寸窗口，只跳过与目标重合的这一层。
            overlay = list.first {
                $0.frame == current.frame && $0.pid != current.pid &&
                    NSRunningApplication(processIdentifier: $0.pid)?.bundleIdentifier == "com.apple.WindowManager"
            }?.id
        }
        guard let top = list.first(where: {
            $0.id != source.id && $0.id != overlay && $0.frame.contains(point)
        }) else { return false }
        return top.id == host.windowNumber || top.id == client
    }

    /// 鼠标松开时系统可能还在收起缩略图，等目标窗口与底板同时显示后再保存。
    static func droppedWindow(_ source: DragSource, host: NSPanel) async -> AXRef? {
        let app = source.app
        let application = AX.application(app.processIdentifier)
        for _ in 0..<16 {
            try? await Task.sleep(nanoseconds: 55_000_000)
            guard !Task.isCancelled, !app.isTerminated, enabled, host.isVisible else { return nil }
            let list = windows()
            guard onStage(host, in: list), app.isActive,
                  let member = list.first(where: { $0.id == source.id && $0.pid == app.processIdentifier }),
                  let element = AX.elements(application, kAXWindowsAttribute).first(where: { AX.windowID($0) == source.id }),
                  AppScanner.isHostable(element),
                  let frame = AX.frame(element), member.frame.isClose(to: frame, within: 4) else { continue }
            return AXRef(element: element)
        }
        return nil
    }

    struct Member {
        let app: NSRunningApplication
        let window: AXUIElement
        let id: Int

        func fits(inside frame: CGRect) -> Bool {
            guard app.isHidden, AX.windowID(window) == id, let bounds = AX.frame(window) else { return false }
            return frame.contains(bounds)
        }

        @MainActor func aloneInStrip(host: NSPanel) -> Bool {
            !app.isActive && !app.isHidden && !app.isTerminated && AX.windowID(window) == id
                && onStage(host, in: windows()) && Strip()?.button(for: id, within: [id]) != nil
        }
    }

    /// 缩略图只露出组内靠前的窗口。动画期间重新选择可操作的成员，按整组进度计时。
    static func join(_ members: [Member], host: NSPanel, permitted: Set<Int>, own: Set<Int>, trusted: Set<Int> = [], restoring: Bool,
                     preserving other: Member?, landing: Landing? = nil) async {
        for item in members where !restoring {
            guard !Task.isCancelled, enabled else { return }
            guard !item.app.isTerminated, AX.windowID(item.window) == item.id else { continue }
            if item.app.isHidden { item.app.unhide() }
            if AX.bool(item.window, kAXMinimizedAttribute) {
                AX.setBool(false, kAXMinimizedAttribute, of: item.window)
            }
        }
        var previous: [Window] = []
        var fewestPending = members.count
        var idle = 0
        var cooldown = 0
        var stable = 0
        while idle < 36, !Task.isCancelled, enabled {
            let locating = members.count == 1 && !restoring && idle < 4 && cooldown == 0
            let list = windows()
            let hostVisible = onStage(host, in: list)
            if hostVisible {
                let pending = members.filter { item in
                    guard !item.app.isTerminated, AX.windowID(item.window) == item.id else { return false }
                    guard let member = list.first(where: { $0.pid == item.app.processIdentifier && $0.id == item.id }),
                          let frame = AX.frame(item.window) else { return true }
                    return !member.frame.isClose(to: frame, within: 4)
                }
                // 与底板同台的单窗会在返回后再次核对编号，只有合组动画需要等待稳定。
                if locating, pending.isEmpty { return }
                if pending.count < fewestPending {
                    fewestPending = pending.count
                    idle = 0
                }
                stable = pending.isEmpty ? stable + 1 : 0
                if stable == 3 { return }
                if !pending.isEmpty, cooldown == 0, !restoring || NSApp.isActive,
                   await joinNext(pending.map { ($0.id, $0.app.processIdentifier) },
                                  in: list, previous: previous, permitted: restoring ? own : permitted, trusted: trusted) {
                    cooldown = 10
                    if let landing { await land(landing) }
                }
            } else {
                stable = 0
                if restoring {
                    // 从调度中心选中了应用时，以它为锚点，只将底板加入当前组。
                    if cooldown == 0, let item = members.first, item.app.isActive,
                       let frame = AX.frame(item.window), AX.windowID(item.window) == item.id,
                       list.contains(where: { $0.id == item.id && $0.frame.isClose(to: frame, within: 4) }),
                       await joinNext([(host.windowNumber, getpid())], in: list, previous: previous,
                                      permitted: permitted.union([host.windowNumber]),
                                      preserving: other?.fits(inside: frame) == true ? other : nil) {
                        cooldown = 10
                    }
                } else if idle == 0 || idle == 10 { host.orderFrontRegardless() }
            }
            previous = list
            idle += 1
            cooldown = max(0, cooldown - 1)
            try? await Task.sleep(nanoseconds: locating && cooldown == 0 ? 16_000_000 : 65_000_000)
        }
    }

    /// 合组时直接在原位显示的窗口。`hidden` 在它藏起来以后摆好位置，`shown` 在重新显示后更新引用。
    struct Landing {
        let member: Member
        let hidden: () -> Void
        let shown: () -> Void
    }

    /// 系统接受点按后窗口已经归组，但还要从缩略图飞到台前。先藏起来，再直接在原位显示。
    private static func land(_ landing: Landing) async {
        let item = landing.member
        for _ in 0..<20 where !item.app.isActive { try? await Task.sleep(nanoseconds: 8_000_000) }
        guard item.app.isActive, !Task.isCancelled else { return }
        item.app.hide()
        for _ in 0..<20 where !item.app.isHidden { try? await Task.sleep(nanoseconds: 8_000_000) }
        if item.app.isHidden { landing.hidden() }
        // 中途取消时也要恢复显示。
        item.app.unhide()
        _ = await activate(item.app, window: item.window) { true }
        landing.shown()
    }

    /// 只点击位置稳定且成员均已获准的缩略图，一次点击后等待系统重新排列。
    private static func joinNext(_ pending: [(id: Int, pid: pid_t)], in list: [Window],
                                 previous: [Window], permitted: Set<Int>, trusted: Set<Int> = [],
                                 preserving other: Member? = nil) async -> Bool {
        guard let strip = Strip() else { return false }
        for item in pending {
            // 从另一个 StitchWindow 窗口移来的应用还和原来的成员在一起。点按会拉走最前面的窗口，轮到它时才能点。
            var permitted = permitted
            if trusted.contains(item.id) {
                let pile = strip.pile(of: item.id)
                guard pile.first == item.id || pile.allSatisfy(permitted.contains) else { continue }
                permitted.formUnion(pile)
            }
            guard let member = list.first(where: { $0.id == item.id && $0.pid == item.pid }),
                  previous.contains(where: { $0.id == item.id && $0.frame == member.frame }),
                  let pile = strip.button(for: item.id, within: permitted),
                  let ids = AX.value(pile, "AXWindowsIDs") as? [Int],
                  ids.contains(item.id), ids.allSatisfy(permitted.contains),
                  let overlay = receiver(member, pile: pile, windows: list, manager: strip.pid) else { continue }
            // 单窗合组时系统可能新建组。点按期间让原组保持两个成员，抬起后恢复隐藏。
            guard !Task.isCancelled, NSEvent.pressedMouseButtons == 0 else { return false }
            let sibling = other?.app.isHidden == true ? other : nil
            if let sibling { AX.raise(sibling.window) }
            defer { if let sibling, !sibling.app.isActive { sibling.app.hide() } }
            return await shiftClick(overlay, pile: pile, members: ids)
        }
        return false
    }

    // 覆盖窗口属于 WindowManager。列表滑出屏幕后仍按系统坐标定位，避免改动应用尺寸。
    private static func receiver(_ member: Window, pile: AXUIElement, windows: [Window], manager: pid_t) -> Window? {
        // 同组缩略图会互相重叠，接收窗口须与目标窗口的几何信息一一对应。
        guard let frame = AX.frame(pile), frame.intersects(member.frame) else { return nil }
        let matches = windows.filter { $0.pid == manager && $0.frame == member.frame }
        return matches.count == 1 ? matches[0] : nil
    }

    private static func shiftClick(_ overlay: Window, pile: AXUIElement, members: [Int]) async -> Bool {
        let number = Int.random(in: 10...30000)
        func mouse(_ kind: NSEvent.EventType) -> CGEvent? {
            guard let event = NSEvent.mouseEvent(
                with: kind, location: .zero, modifierFlags: .shift,
                timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: overlay.id,
                context: nil, eventNumber: number, clickCount: 1, pressure: kind == .leftMouseDown ? 1 : 0
            )?.cgEvent else { return nil }
            event.location = CGPoint(x: overlay.frame.midX, y: overlay.frame.midY)
            event.setIntegerValueField(.mouseEventWindowUnderMousePointer, value: Int64(overlay.id))
            event.setIntegerValueField(.mouseEventWindowUnderMousePointerThatCanHandleThisEvent, value: Int64(overlay.id))
            event.setIntegerValueField(.eventTargetUnixProcessID, value: Int64(overlay.pid))
            return event
        }

        guard let down = mouse(.leftMouseDown), let up = mouse(.leftMouseUp),
              (AX.value(pile, "AXWindowsIDs") as? [Int]) == members,
              NSEvent.pressedMouseButtons == 0, !Task.isCancelled else { return false }
        down.postToPid(overlay.pid)
        // 即使切换被取消，也要配对发送抬起事件。
        try? await Task.sleep(nanoseconds: 45_000_000)
        up.timestamp = UInt64(ProcessInfo.processInfo.systemUptime * 1_000_000_000)
        up.postToPid(overlay.pid)
        return true
    }

    /// 隐藏应用重新显示后才能接收激活请求，同组切换由目标窗口直接接管前台。
    static func activate(_ app: NSRunningApplication, window: AXUIElement, current: () -> Bool) async -> Bool {
        guard current(), !app.isTerminated, let url = app.bundleURL else { return false }
        if !app.isActive {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.addsToRecentItems = false
            guard let opened = try? await NSWorkspace.shared.openApplication(at: url, configuration: configuration),
                  opened.processIdentifier == app.processIdentifier else { return false }
        }
        for _ in 0..<18 {
            guard !Task.isCancelled, current(), !app.isTerminated else { return false }
            if app.isActive, !app.isHidden {
                AX.raise(window)
                return true
            }
            try? await Task.sleep(nanoseconds: 45_000_000)
        }
        return false
    }

    /// 按窗口编号收起同台窗口。已关窗或已独占缩略图时可直接解除托管。
    static func detach(_ app: NSRunningApplication, id: Int?, host: NSPanel, prepare: () -> Void) async -> Bool {
        let pid = app.processIdentifier
        let application = AX.application(pid)
        func closed() -> Bool {
            guard id.flatMap({ WindowMotion.frame(of: CGWindowID($0)) }) == nil,
                  let available = AX.value(application, kAXWindowsAttribute) as? [AXUIElement] else { return false }
            return !available.contains(where: AppScanner.isHostable)
        }
        guard !Task.isCancelled, enabled else { return false }
        if app.isTerminated || closed() { return true }
        guard let id, onStage(host, in: windows()) else { return false }
        if !app.isHidden, !app.isActive, Strip()?.button(for: id, within: [id]) != nil { return true }
        prepare()
        var deadline = ContinuousClock.now + .seconds(2)
        var submitted = false
        while ContinuousClock.now < deadline {
            do { try await Task.sleep(for: .milliseconds(submitted ? 50 : 20)) }
            catch { return false }
            if app.isTerminated || closed() { return true }
            guard enabled else { return false }
            let list = windows()
            guard !app.isHidden, onStage(host, in: list) else { continue }
            if !app.isActive, Strip()?.button(for: id, within: [id]) != nil {
                return true
            }
            guard !submitted,
                  let window = AX.elements(application, kAXWindowsAttribute).first(where: { AX.windowID($0) == id }),
                  let frame = AX.frame(window), !AX.bool(window, "AXFullScreen"),
                  list.contains(where: { $0.id == id && $0.pid == pid && $0.frame.isClose(to: frame, within: 4) })
            else { continue }
            // 台前调度会把收起的窗口放入缩略图区。写入超时也可能已送达，只检查分组，不重复发送。
            guard enabled, !Task.isCancelled, AX.windowID(window) == id else { return false }
            let result = AXUIElementSetAttributeValue(window, kAXMinimizedAttribute as CFString, kCFBooleanTrue)
            guard result == .success || result == .cannotComplete else { return false }
            submitted = true
            deadline = ContinuousClock.now + .seconds(2)
        }
        return false
    }
}
