import AppKit
import ApplicationServices
import StitchWindowCore
import ServiceManagement

enum HostMode: Equatable {
    /// 贴在应用窗口后面。
    case stitched
    /// 没有可贴合的窗口，独立显示引导内容。
    case standalone
    /// 应用被最小化、隐藏、全屏或关闭，底板随之收起。
    case hidden
}

@MainActor
protocol StitchControllerDelegate: AnyObject {
    func stitchDidChange()
    func stitchApplyHost(mode: HostMode, frame: CGRect?, dragging: Bool)
    /// 把底板排到指定窗口正下方。
    func stitchOrderHost(below windowNumber: Int)
    var stitchPanel: NSPanel { get }
    var stitchRail: RailView { get }
    func stitchSetGrouped(_ grouped: Bool)
    func stitchShowNotice(_ text: String)
}

@MainActor
final class StitchController {
    weak var delegate: StitchControllerDelegate?

    private(set) var apps: [HostedApp]
    private(set) var activeID: String?
    private(set) var isTrusted = AX.isTrusted
    private(set) var mode: HostMode = .standalone
    private(set) var preferences: Preferences

    /// 还没有保存过任何设置，用来决定是否显示开场引导。
    let isFirstRun: Bool
    private let file: PreferencesFile
    private lazy var hotKeys = HotKeys { [weak self] in self?.activate(position: $0) }
    /// 设置后由本应用接收 Esc，用完必须清空。
    var onEscape: (() -> Void)? {
        get { hotKeys.onEscape }
        set { hotKeys.onEscape = newValue }
    }
    private let scanQueue = DispatchQueue(label: "stitchwindow.scan", qos: .userInitiated)
    private let actionQueue = DispatchQueue(label: "stitchwindow.action", qos: .userInteractive)
    private lazy var follow = FollowLoop { [weak self] in self?.handleFollow($0) }

    private var snapshots: [String: AppSnapshot] = [:]
    /// 保留隐藏前的快照，后续扫描可能已无法枚举原窗口。
    private var hiddenByUs: [pid_t: AppSnapshot] = [:]
    /// 当前应用窗口的实际位置。
    private(set) var clientFrame: CGRect?
    /// 切换时沿用的窗口左上角。
    private var sharedOrigin: CGPoint?
    /// 由本应用设定或首次读到的窗口大小。与它不同的大小才是用户调整的，需要记住。
    private var knownSize: CGSize?
    /// 底板正在跟随的应用。
    private var followedID: String?
    private var isScanning = false
    private var needsRescan = false
    private var hostDrag: (window: AXRef, positions: LatestFrame<CGPoint>)?
    private var isDraggingHost: Bool { hostDrag != nil }
    private var isDraggingWindow: Bool {
        isDraggingHost || isResizing || stray != nil || (mode == .stitched && followedID != nil && NSEvent.pressedMouseButtons & 1 != 0)
    }
    private var lastMove: TimeInterval = 0
    private var visibilityChecks = 0
    /// 只有主动请求的应用才需要移交焦点，外部切换只跟随系统前台。
    private var requestedID: String? {
        didSet { handoff = nil }
    }
    /// 等底板取得激活权后才能隐藏旧应用。新的请求或外部切换会取消交接。
    private var handoff: (previous: pid_t, target: NSRunningApplication)?
    /// PID 对应当前已合组的窗口编号，应用重开窗口后要重新确认。
    private var grouped: [pid_t: Int] = [:]
    /// 调度中心可能把隐藏成员分别拆出原组。保留其身份，等选中时再核实归属。
    private var unconfirmedWindows: Set<Int> = []
    private(set) var stageEnabled = false
    private var groupExisting = false
    private var stageTask: Task<Void, Never>?
    private var removingID: String?
    private var deferredActivation: String?
    private var stageParticipants: Set<pid_t> = []
    var isGrouping: Bool { !stageParticipants.isEmpty }
    private var didInitialScan = false

    /// 进程仍在运行时，先定位主窗口。只有发出开窗请求后才进入等待。
    private enum PendingWindow {
        case locating(String, dropped: AXRef?)
        case opening(String, until: Date, source: pid_t?)

        var id: String {
            switch self {
            case .locating(let id, _), .opening(let id, _, _): return id
            }
        }
    }

    private var pendingWindow: PendingWindow?
    private var isSwitching: Bool { requestedID != nil || pendingWindow != nil }
    private var scanTimer: Timer?
    private var visibilityTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var inputMonitor: Any?
    private lazy var mouseMonitor = WindowMouseMonitor(controller: self)
    private var restoreFrame: CGRect?

    /// 几个应用正同时显示。
    private(set) var isFocusing = false
    /// 同台时整个内容区的位置。
    private var focusArea: CGRect?
    /// 实际摆放时发现的最小尺寸。
    private var minimums: [String: CGSize] = [:]
    /// 开始跟随时当前这块与内容区的位置，移动时据此推算内容区。
    private var focusAnchor: (frame: CGRect, area: CGRect)?
    /// 用户正在拖动或改变当前这块的大小。
    private var isAdjustingPane = false
    /// 应用自己改大小时，按下那一刻的排列和位置。
    private var paneResize: (layout: FocusLayout, area: CGRect)?
    /// 按下时的状态。
    private var resizing: (grip: FocusLayout.Grip, layout: FocusLayout, area: CGRect, start: CGPoint)?
    private var resizePoint = CGPoint.zero
    private var watchTimer: Timer?
    /// 没有按着鼠标时各块的实际大小，用来发现用户直接改了哪一块。
    private var paneSizes: [String: CGSize] = [:]
    private var stray: (id: String, layout: FocusLayout, area: CGRect)?
    /// 前台最近一次属于同台某一块的时间。
    private var paneFrontTime: TimeInterval = 0
    /// 已经在台上显示过的窗口。显示过又消失才算关闭，排除还没展开的。
    private var shownPanes: [String: Int] = [:]
    private var missingPanes: [String: Int] = [:]
    private var lastPlaced: String?
    private let mover = PaneMover()

    init(file: PreferencesFile) {
        self.file = file
        // 损坏的文件会在读取时移走，要先判断。
        isFirstRun = !file.exists
        preferences = file.read()
        apps = preferences.hostedApps.map { HostedApp(entry: $0, name: Self.displayName($0.path)) }
    }

    // MARK: - 状态


    func icon(for app: HostedApp) -> NSImage {
        NSWorkspace.shared.icon(forFile: app.entry.path)
    }

    private static func displayName(_ path: String) -> String {
        let name = FileManager.default.displayName(atPath: path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    // MARK: - 生命周期

    func start() {
        hotKeys.apply(preferences.shortcuts)
        let center = NSWorkspace.shared.notificationCenter
        let handlers: [(Notification.Name, @MainActor (StitchController, pid_t) -> Void)] = [
            (NSWorkspace.didActivateApplicationNotification, { $0.applicationActivated($1) }),
            (NSWorkspace.didHideApplicationNotification, { $0.applicationHidden($1) }),
            (NSWorkspace.didUnhideApplicationNotification, { controller, _ in controller.scan() }),
            (NSWorkspace.didLaunchApplicationNotification, { controller, _ in controller.scan() }),
            (NSWorkspace.didTerminateApplicationNotification, { controller, _ in controller.scan() })
        ]
        for (name, handler) in handlers {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                let pid = app?.processIdentifier ?? 0
                MainActor.assumeIsolated {
                    if let self { handler(self, pid) }
                }
            })
        }
        inputMonitor = NSEvent.addGlobalMonitorForEvents(
            matching: [.leftMouseDown, .leftMouseDragged, .leftMouseUp]
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.follow.boost() }
        }
        scanTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.scan() }
        }
        // 最小化、台前调度收起、切换桌面空间不一定有通知，定期核对底板该不该显示。
        visibilityTimer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.reconcileActive() }
        }
        updateStageMode()
        setMode(.standalone)
        scan()
    }

    /// 退出前显示所有由本应用隐藏的应用。
    func shutdown() {
        requestedID = nil
        rememberCurrentSize()
        // 使切换后排队的可见性检查失效，避免退出时把刚恢复的窗口再次隐藏。
        activeID = nil
        pendingWindow = nil
        grouped.removeAll()
        scanTimer?.invalidate()
        visibilityTimer?.invalidate()
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers.removeAll()
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        inputMonitor = nil
        mouseMonitor.stop()
        stopFollowing()
        stageTask?.cancel()
        hiddenByUs.keys.forEach { NSRunningApplication(processIdentifier: $0)?.unhide() }
        hiddenByUs.removeAll()
        save()
    }

    // MARK: - 扫描

    func scan() {
        guard scanTimer?.isValid == true else { return }
        let trusted = AX.isTrusted
        if trusted != isTrusted {
            isTrusted = trusted
            updateMouseMonitor()
            delegate?.stitchDidChange()
        }
        guard trusted, !isGrouping else { return }
        guard !isScanning else {
            needsRescan = true
            return
        }
        isScanning = true
        let running = AppScanner.runningApps()
        let ids = Set(apps.map(\.id))
        let scanningID = pendingWindow?.id
        let targets = apps.compactMap { app -> AppScanner.Target? in
            guard let process = running.first(where: { $0.bundleIdentifier == app.id }) else { return nil }
            let current: AXRef?
            // 重新定位时只保留明确拖入的窗口，避免沿用刚关闭的窗口引用。
            if case .locating(app.id, let dropped) = pendingWindow {
                current = dropped
            } else {
                current = snapshots[app.id].flatMap { $0.pid == process.processIdentifier ? $0.window?.ref : nil }
            }
            return AppScanner.Target(bundleID: app.id, pid: process.processIdentifier, current: current)
        }
        scanQueue.async { [weak self] in
            let result = AppScanner.snapshots(of: targets)
            let badges = AppScanner.dockBadges(for: ids)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { self?.merge(result, badges: badges, scanningID: scanningID) }
            }
        }
    }

    private func merge(_ found: [AppSnapshot], badges: [String: String], scanningID: String?) {
        isScanning = false
        // 台前调度动画期间的扫描可能仍指向切换前的窗口。
        guard scanTimer?.isValid == true, !isGrouping else { return }
        let previousWindow = activeID.flatMap { snapshots[$0]?.window }
        snapshots = Dictionary(uniqueKeysWithValues: found.map { ($0.bundleID, $0) })
        hiddenByUs = hiddenByUs.filter { snapshots[$0.value.bundleID]?.pid == $0.key }
        if stageEnabled {
            let stable = !isSwitching && !isDraggingHost && NSEvent.pressedMouseButtons == 0
                && ProcessInfo.processInfo.systemUptime - lastMove > 0.5
            refreshGroup(on: stable ? delegate?.stitchPanel : nil)
        }

        let previous = apps
        for index in apps.indices {
            apps[index].pid = snapshots[apps[index].id]?.pid
            apps[index].badge = badges[apps[index].id]
        }
        let isFirst = !didInitialScan
        didInitialScan = true

        if let requestedID, snapshots[requestedID] == nil { self.requestedID = nil }
        if let activeID, snapshots[activeID] == nil, isFocusing, !isSwitching {
            paneLeft(activeID)
        } else if let activeID, snapshots[activeID] == nil {
            // 后台应用退出时保留用户当前的前台，避免自动切回其他已加入的应用。
            if NSApp.isActive, !isSwitching {
                activateFallback()
            } else {
                self.activeID = nil
                hideHost()
            }
        } else if let activeID, let window = snapshots[activeID]?.window,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == snapshots[activeID]?.pid,
                  previousWindow.map({ !CFEqual(window.ref.element, $0.ref.element) }) ?? true {
            // 原来的窗口已关闭，改为拼接同一应用的另一个窗口。
            alignWindow(window)
        }
        if let pendingWindow {
            // 添加前启动的扫描不包含新选择，等下一轮再决定是否开窗。
            if scanningID == pendingWindow.id { resumeSwitch(pendingWindow) }
        } else if isFirst, let first = apps.first(where: canShow) {
            activate(first.id)
        } else {
            reconcileActive()
        }
        if apps != previous || isFirst { delegate?.stitchDidChange() }
        if needsRescan {
            needsRescan = false
            scan()
        }
    }

    private func activateFallback() {
        activeID = nil
        clientFrame = nil
        stopFollowing()
        // 移除当前项期间，用户新选的应用优先于侧栏第一项。
        if removingID != nil, deferredActivation != nil { return }
        if let next = nextApp {
            activate(next.id)
        } else {
            setMode(.standalone)
        }
    }

    /// 应用被隐藏时读不到窗口，但仍可以切换过去。
    private func canShow(_ app: HostedApp) -> Bool {
        guard let snapshot = snapshots[app.id] else { return false }
        return snapshot.window != nil || hiddenByUs[snapshot.pid] != nil
    }

    /// 应用自行显示、最小化或进入全屏后，让底板状态与之一致。
    private func reconcileActive() {
        // 拖动时避免在主线程等待目标应用响应可见性查询。
        guard !isGrouping, !isDraggingWindow else { return }
        updateStageMode()
        if groupExisting, !isSwitching, let activeID, let current = snapshots[activeID],
           current.window != nil, NSWorkspace.shared.frontmostApplication?.processIdentifier == current.pid {
            activate(activeID)
            return
        }
        syncFrontmost()
        guard !isSwitching, let activeID, let snapshot = snapshots[activeID] else { return }
        // 扫描结果可能早于刚发生的切换，可见状态以此刻读到的为准。
        guard let window = snapshot.window,
              NSRunningApplication(processIdentifier: snapshot.pid)?.isHidden == false,
              !AX.bool(window.ref.element, kAXMinimizedAttribute),
              !AX.bool(window.ref.element, "AXFullScreen") else {
            if isFocusing, snapshot.window.map({ !AX.bool($0.ref.element, "AXFullScreen") }) ?? true { paneLeft(activeID) }
            else if mode == .stitched { hideHost() }
            return
        }
        if visibilityChecks == 0 { checkVisibility(delays: [0]) }
    }

    private func scheduleWindowScan() {
        // 复用周期扫描，避免多条激活通知分别启动轮询。
        scanTimer?.fireDate = Date(timeIntervalSinceNow: 0.3)
    }

    // MARK: - 切换

    private func resumeSwitch(_ pending: PendingWindow) {
        if case .opening(let id, let deadline, _) = pending, snapshots[id]?.window == nil {
            if Date() < deadline { return scheduleWindowScan() }
            pendingWindow = nil
            if isFocusing { paneLeft(id) }
            delegate?.stitchShowNotice("没有等到窗口，请确认应用已打开一个窗口")
            reconcileActive()
            return
        }
        // 首次扫描为空时也交给切换流程，由它决定复用隐藏窗口还是请求重开。
        pendingWindow = nil
        activate(pending.id)
    }

    /// 切换到侧栏中第 `position` 个应用（从 0 开始），没有那么多应用时不做任何事。
    func activate(position: Int) {
        guard apps.indices.contains(position) else { return }
        activate(apps[position].id)
    }

    func activate(_ id: String) {
        // 重复点击立即检查新窗口，沿用已经发出的开窗请求。
        if pendingWindow?.id == id { return scan() }
        // 自动合组期间只保留最后一次选择，结束后由扫描接续切换。
        if isGrouping {
            guard id != removingID, apps.contains(where: { $0.id == id }) else { return }
            deferredActivation = id
            return
        }
        replacePane(with: id)
        switchTo(id, allowGrouping: true)
    }

    private func switchTo(_ id: String, allowGrouping: Bool) {
        guard !isGrouping else { return }
        guard let hosted = apps.first(where: { $0.id == id }) else { return }
        guard isTrusted else {
            setMode(.standalone)
            return
        }
        rememberCurrentSize()
        requestedID = nil
        let snapshot = snapshots[id]
        let hidden = snapshot.flatMap { hiddenByUs[$0.pid]?.window }
        guard let snapshot, let window = snapshot.window ?? hidden else {
            openWindow(for: hosted, snapshot: snapshot)
            return
        }
        guard let app = NSRunningApplication(processIdentifier: snapshot.pid) else { return }
        pendingWindow = nil
        updateStageMode()
        let needsRejoin = allowGrouping && stageEnabled && !groupExisting
            && grouped[snapshot.pid].map(unconfirmedWindows.contains) == true
        if allowGrouping, snapshot.window != nil, !needsRejoin, joinStageIfNeeded(target: id) { return }
        requestedID = id
        let source = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let target = sharedFrame(for: window, id: id)
        let ref = window.ref
        // 隐藏时先摆好窗口，跨进程操作结束后再确认用户仍停留在本次切换。
        actionQueue.async { [weak self] in
            let frame = snapshot.window.flatMap { AX.frame($0.ref.element) }
            if let frame {
                if frame != target { AX.setFrame(target, of: ref.element) }
                if window.isMinimized { AX.setBool(false, kAXMinimizedAttribute, of: ref.element) }
            } else if let original = hidden?.windowWhileHidden(), app.isHidden,
                      let bounds = AX.frame(original), bounds != target {
                // 这里只写入布局，窗口重新出现后仍按系统当前的窗口列表确认分组。
                AX.setFrame(target, of: original)
            }
            DispatchQueue.main.async {
                guard let self, self.requestedID == id, !self.isGrouping else { return }
                let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
                if frame == nil, front == source || front == snapshot.pid {
                    self.requestedID = nil
                    if self.hiddenByUs[snapshot.pid] != nil {
                        self.openWindow(for: hosted, snapshot: snapshot)
                    } else {
                        // 关窗后立即点击时，缓存仍指向旧窗口。先核对是否还有同应用的其他窗口。
                        self.pendingWindow = .locating(id, dropped: nil)
                        self.scan()
                    }
                } else if front == snapshot.pid {
                    self.syncFrontmost()
                } else if front == source, self.stageEnabled {
                    // 先按共享布局摆好隐藏窗口，再把它加入当前台前组，避免激活独立组时收走底板。
                    if needsRejoin, self.joinStageIfNeeded(target: id) { return }
                    Task { @MainActor in
                        let active = await StageGrouper.activate(app, window: ref.element) {
                            self.requestedID == id && !self.isGrouping
                        }
                        guard self.requestedID == id else { return }
                        if active { self.syncFrontmost() }
                        else { self.requestedID = nil }
                    }
                } else if front != source || !self.requestActivation(of: app) {
                    self.requestedID = nil
                }
            }
        }
    }

    private func openWindow(for hosted: HostedApp, snapshot: AppSnapshot?) {
        let deadline = Date(timeIntervalSinceNow: snapshot == nil ? 20 : 6)
        let source = reopenSource(for: snapshot)
        pendingWindow = .opening(hosted.id, until: deadline, source: source)
        let configuration = NSWorkspace.OpenConfiguration()
        // 提前激活会让台前调度收走整个分组。等扫描到窗口再合组、交接焦点。
        let hidden = snapshot.flatMap { hiddenByUs.removeValue(forKey: $0.pid) }
        configuration.activates = !stageEnabled && hidden == nil
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: hosted.entry.path), configuration: configuration)
        scheduleWindowScan()
    }

    private func reopenSource(for target: AppSnapshot?) -> pid_t? {
        guard stageEnabled, mode == .stitched, let target, grouped[target.pid] == nil,
              let activeID, let pid = snapshots[activeID]?.pid, pid != target.pid,
              confirmedWindow(for: pid) != nil, NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
        else { return nil }
        return pid
    }

    /// 非激活式侧栏需要先取得前台，才能把激活权交给目标应用。
    private func requestActivation(of app: NSRunningApplication) -> Bool {
        if #available(macOS 14.0, *) {
            if mode == .stitched, let activeID, let previous = snapshots[activeID]?.pid,
               previous != app.processIdentifier, !stageEnabled,
               NSWorkspace.shared.frontmostApplication?.processIdentifier == previous {
                handoff = (previous, app)
                return NSRunningApplication.current.activate(options: [])
            }
            NSApp.activate()
            return passActivation(to: app)
        }
        app.unhide()
        return app.activate(options: [.activateIgnoringOtherApps])
    }

    /// 底板接住焦点后，在同一轮事件中交换可见性，避免旧窗口先进入台前调度缩略图。
    @available(macOS 14.0, *)
    private func passActivation(to app: NSRunningApplication, hiding previous: pid_t? = nil) -> Bool {
        guard !app.isTerminated else { return false }
        app.unhide()
        if let previous { hide([previous]) }
        NSApp.yieldActivation(to: app)
        return app.activate(from: .current, options: [])
    }

    /// 系统确认前台后再更新选中项和窗口跟随目标。
    private func syncFrontmost() {
        guard isTrusted, !isGrouping, pendingWindow == nil,
              let front = NSWorkspace.shared.frontmostApplication, !front.isHidden,
              let id = front.bundleIdentifier, apps.contains(where: { $0.id == id && $0.pid == front.processIdentifier }),
              requestedID == id || (requestedID == nil && activeID != id),
              let window = snapshots[id]?.window else { return }
        let requested = requestedID == id
        // 独立分组的激活不能把底板带走，手动合组后由扫描确认同台再接管。
        if stageEnabled, !requested, grouped[front.processIdentifier] == nil { return }
        requestedID = nil
        rememberCurrentSize()
        replacePane(with: id)
        activeID = id
        hiddenByUs.removeValue(forKey: front.processIdentifier)
        if !stageEnabled { hide(apps.filter { $0.id != id }.compactMap(\.pid)) }
        alignWindow(window, preparedFor: requested ? front : nil)
        delegate?.stitchDidChange()
    }

    private func sharedFrame(for window: AppWindow, id: String?) -> CGRect {
        if isFocusing, let id, let frame = paneFrames[id] { return frame }
        return fitted(CGRect(
            origin: sharedOrigin ?? window.frame.origin,
            size: preferences.sharedWindowSize ?? window.frame.size
        ))
    }

    private func alignWindow(_ window: AppWindow, preparedFor app: NSRunningApplication? = nil) {
        let target = sharedFrame(for: window, id: activeID)
        if isFocusing {
            clientFrame = focusArea
        } else {
            if preferences.sharedWindowSize == nil { preferences.sharedWindowSize = target.size }
            sharedOrigin = target.origin
            clientFrame = target
        }
        lastMove = 0
        stopFollowing()
        if mode == .stitched { applyHost() }
        actionQueue.async {
            // 主动切换已预排窗口，外部切换只同步尺寸和位置。
            if let app {
                if app.isActive { AX.raise(window.ref.element) }
            } else if AX.frame(window.ref.element) != target {
                AX.setFrame(target, of: window.ref.element)
            }
        }
        if isFocusing { arrangePanes() }
        orderHost()
    }

    /// 只恢复由 StitchWindow 主动隐藏的应用，保留用户自行隐藏的状态。
    private func hide(_ pids: [pid_t]) {
        for pid in pids {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isHidden,
                  let id = app.bundleIdentifier, let snapshot = snapshots[id], snapshot.pid == pid,
                  !isFocusing || !paneIDs.contains(id) else { continue }
            // hide() 的返回值不可靠，隐藏成功时也可能是 false，因此先登记，保证退出时能恢复。
            hiddenByUs[pid] = snapshot
            app.hide()
        }
    }

    private func hideOtherMembers(except pid: pid_t) {
        // 合组时系统会重新显示窗口，交给 hide 按当前的 isHidden 判断。
        hide(grouped.keys.filter { $0 != pid })
    }

    private func attachHost(to window: AppWindow, frame: CGRect) {
        let area = isFocusing ? focusArea ?? frame : frame
        clientFrame = area
        focusAnchor = isFocusing ? (frame, area) : nil
        isAdjustingPane = false
        paneResize = nil
        setMode(.stitched)
        followedID = activeID
        knownSize = area.size
        follow.start(window.ref)
    }

    private func stopFollowing() {
        hostDrag = nil
        followedID = nil
        follow.stop()
    }

    /// 应用以原尺寸显示在当前桌面时，把底板排到它正下方；否则收起底板。
    /// 应用在其他桌面空间，或被台前调度收进侧边缩略图时，都属于后一种情况。
    private func checkVisibility(delays: [TimeInterval]) {
        guard let id = activeID, let delay = delays.first else { return }
        visibilityChecks += 1
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self else { return }
            self.visibilityChecks -= 1
            guard !self.isGrouping, !self.isSwitching, self.activeID == id,
                  let snapshot = self.snapshots[id], let window = snapshot.window else { return }
            // 移动过程中两个接口读到的位置不同步，等停下来再判断。
            if self.isDraggingWindow || ProcessInfo.processInfo.systemUptime - self.lastMove < 0.5 {
                self.checkVisibility(delays: [0.3])
                return
            }
            guard let frame = AX.frame(window.ref.element), let host = self.delegate?.stitchPanel else { return }
            let shown = StageGrouper.presentation(pid: snapshot.pid, frame: frame, host: host)
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            if self.restoreStageIfNeeded(snapshot, shown: shown, host: host, front: front) { return }
            if let number = shown.client {
                if self.mode != .stitched || self.followedID != id { self.attachHost(to: window, frame: frame) }
                self.follow.setWindowNumber(number)
                if self.isFocusing { self.raiseCoveredPanes(front: front) }
                self.delegate?.stitchOrderHost(below: self.lowestPane ?? number)
                // 新窗口确实在台前且底板已就位，才隐藏同组的其他应用。
                if self.stageEnabled, shown.host, self.grouped[snapshot.pid] == number, front == snapshot.pid {
                    self.hideOtherMembers(except: snapshot.pid)
                }
            } else if delays.count == 1, self.mode != .hidden, self.grouped[snapshot.pid] == nil {
                // 合为一组后，底板和应用一起收进左侧缩略图，不需要单独收起。
                self.hideHost()
            }
            self.checkVisibility(delays: Array(delays.dropFirst()))
        }
    }

    /// 窗口切换带动画，稍后才到位，因此检查几次。
    private func orderHost() {
        checkVisibility(delays: [0, 0.1, 0.2, 0.3, 0.4])
    }

    private func applicationActivated(_ pid: pid_t) {
        if let stageTask {
            // 分离时不能再把底板排到正在离开的窗口下方，否则系统会将底板一起收走。
            if pid == getpid(), removingID == nil { reorderNow() }
            // 用户离开本次合组时，禁止后续事件把第三方窗口带回前台。
            if !stageParticipants.contains(pid) {
                pendingWindow = nil
                stageTask.cancel()
            }
            return
        }
        if pid == ProcessInfo.processInfo.processIdentifier {
            if #available(macOS 14.0, *), let handoff {
                self.handoff = nil
                if !passActivation(to: handoff.target, hiding: handoff.previous) { requestedID = nil }
            }
            return
        }
        if case .opening(let id, let deadline, let source?) = pendingWindow,
           snapshots[id]?.pid == pid, stageEnabled, mode == .stitched,
           let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front == pid || front == source {
            // 微信可能先激活再开窗。底板只接一次焦点，避免系统在合组前收走原组。
            pendingWindow = .opening(id, until: deadline, source: nil)
            NSApp.activate(ignoringOtherApps: true)
            scan()
            return
        }
        // 进程可以先于窗口激活，只有已取得目标窗口的交接才隐藏旧应用。
        if mode == .stitched, let target = requestedID, snapshots[target]?.pid == pid,
           let activeID, let previous = snapshots[activeID]?.pid, previous != pid,
           hiddenByUs[previous] == nil, !stageEnabled {
            hide([previous])
        }
        // 激活通知可能早于前台属性更新，下一轮主循环按最终的前台进程同步。
        DispatchQueue.main.async { [weak self] in
            guard let self, !self.isGrouping, let front = NSWorkspace.shared.frontmostApplication,
                  front.processIdentifier == pid else { return }
            let id = front.bundleIdentifier
            if self.requestedID != id { self.requestedID = nil }
            if self.pendingWindow?.id != id { self.pendingWindow = nil }
            guard let id, self.apps.contains(where: { $0.id == id }) else {
                self.reconcileActive()
                return
            }
            if self.snapshots[id]?.window == nil { self.scan() }
            else if id == self.activeID, self.requestedID == nil { self.orderHost() }
            else { self.syncFrontmost() }
        }
    }

    private func applicationHidden(_ pid: pid_t) {
        // 内部交接时旧应用可能先发出隐藏通知，底板要留给新窗口。
        if !isGrouping, hiddenByUs[pid] == nil, let activeID, snapshots[activeID]?.pid == pid { hideHost() }
    }

    private func hideHost() {
        rememberCurrentSize()
        stopFollowing()
        setMode(.hidden)
    }

    private func setMode(_ next: HostMode) {
        if mode != next {
            mode = next
            if next != .hidden { delegate?.stitchSetGrouped(stageEnabled) }
            updateMouseMonitor()
        }
        applyHost()
    }

    private func applyHost(dragging: Bool = false) {
        let frame = mode == .stitched ? clientFrame.map(host(for:)) : nil
        delegate?.stitchApplyHost(mode: mode, frame: frame, dragging: dragging)
    }

    /// 点击 Dock 图标或菜单栏「恢复窗口」。
    func showMain() {
        if let id = activeID ?? (apps.first(where: canShow) ?? apps.first)?.id {
            activate(id)
        } else {
            setMode(.standalone)
        }
    }

    /// 本应用的窗口关闭后，把前台还给当前应用。
    func returnFocus() {
        guard !isGrouping, !isSwitching, mode == .stitched, let activeID else { return }
        activate(activeID)
    }

    func reorder() { orderHost() }

    /// 菜单弹出期间主线程只处理菜单事件，因此必须同步排好。
    func reorderNow() {
        if isFocusing, mode == .stitched {
            if let lowestPane { delegate?.stitchOrderHost(below: lowestPane) }
            return
        }
        guard mode == .stitched, let activeID, let pid = snapshots[activeID]?.pid, let clientFrame,
              let host = delegate?.stitchPanel,
              let number = StageGrouper.presentation(pid: pid, frame: clientFrame, host: host).client else {
            return
        }
        delegate?.stitchOrderHost(below: number)
    }

    // MARK: - 台前调度分组

    private func confirmedWindow(for pid: pid_t) -> Int? {
        guard let number = grouped[pid], !unconfirmedWindows.contains(number) else { return nil }
        return number
    }

    /// 模式切换只更新底板和成员记录，真正合组需等到用户回到 StitchWindow。
    private func updateStageMode() {
        let enabled = StageGrouper.enabled
        guard enabled != stageEnabled else { return }
        stageEnabled = enabled
        updateMouseMonitor()
        groupExisting = enabled
        grouped.removeAll()
        unconfirmedWindows.removeAll()
        delegate?.stitchSetGrouped(enabled)
        if enabled {
            hiddenByUs.keys.forEach { NSRunningApplication(processIdentifier: $0)?.unhide() }
            hiddenByUs.removeAll()
            needsRescan = true
        } else if let activeID, mode == .stitched {
            hide(apps.filter { $0.id != activeID }.compactMap(\.pid))
        }
        delegate?.stitchDidChange()
    }

    private func updateMouseMonitor() {
        if isTrusted && (mode == .stitched || (stageEnabled && mode == .standalone)) { mouseMonitor.start() }
        else { mouseMonitor.stop() }
    }

    var dropHost: NSPanel? {
        guard isTrusted, stageEnabled, !isGrouping, !isSwitching, !isDraggingHost, mode != .hidden,
              let host = delegate?.stitchPanel, host.isVisible, NSApp.keyWindow == nil else { return nil }
        return host
    }

    var dropRail: RailView? { delegate?.stitchRail }
    var dropClientIDs: Set<Int> {
        guard mode == .stitched else { return [] }
        if isFocusing { return paneNumbers }
        guard let activeID, let window = snapshots[activeID]?.window else { return [] }
        return AX.windowID(window.ref.element).map { [$0] } ?? []
    }

    /// 隐藏后系统暂时不列出窗口，仍用原窗口编号保留分组。窗口重建时重新核对。
    @discardableResult
    private func refreshGroup(on host: NSPanel?, restoring member: StageGrouper.Member? = nil) -> Bool {
        let visible = host.flatMap { StageGrouper.members(with: $0, candidates: Array(snapshots.values)) }
        if let member {
            // 再次进入调度中心时底板也变成预览，保留原组，等回到桌面后再判断。
            guard let visible else { return false }
            // 系统可能只把底板带回前台。确认目标已归组后，按原成员列表隐藏上一窗口。
            let pid = member.app.processIdentifier
            if visible[pid] == member.id {
                hideOtherMembers(except: pid)
                unconfirmedWindows = Set(grouped.values)
            } else {
                grouped.removeValue(forKey: pid)
            }
        }
        var next = visible ?? [:]
        for item in snapshots.values {
            // 选中底板时应用可能还在缩略图中，保留已确认的窗口编号供恢复时核对。
            guard let number = grouped[item.pid], visible == nil || hiddenByUs[item.pid] != nil
                    || (mode == .stitched && item.bundleID == activeID) else { continue }
            let current = item.window.flatMap { AX.windowID($0.ref.element) }
            guard (current ?? hiddenByUs[item.pid]?.window?.number) == number else { continue }
            next[item.pid] = number
        }
        grouped = next
        unconfirmedWindows.formIntersection(next.values)
        if let visible { unconfirmedWindows.subtract(visible.values) }
        return true
    }

    /// 退出调度中心可能沿用原前台进程。按已合组的窗口编号恢复，保持后台成员隐藏。
    private func restoreStageIfNeeded(_ snapshot: AppSnapshot, shown: StageGrouper.Presentation,
                                      host: NSPanel, front: pid_t?) -> Bool {
        guard stageEnabled, mode == .stitched, host.isVisible,
              NSApp.keyWindow == nil, NSEvent.pressedMouseButtons == 0,
              let number = grouped[snapshot.pid],
              shown.isSplit(clientPID: snapshot.pid, hostID: host.windowNumber, front: front, grouped: grouped),
              let window = snapshot.window?.ref.element, AX.windowID(window) == number,
              !AX.bool(window, kAXMinimizedAttribute), !AX.bool(window, "AXFullScreen"),
              let app = NSRunningApplication(processIdentifier: snapshot.pid), !app.isHidden else { return false }
        let member = StageGrouper.Member(app: app, window: window, id: number)
        joinStage([member], target: snapshot.bundleID, host: host, restoring: true)
        return true
    }

    private func joinStageIfNeeded(target: String) -> Bool {
        guard stageEnabled, let host = delegate?.stitchPanel else { return false }
        refreshGroup(on: host)
        // 让目标最后加入，系统自然激活它，避免每加入一个成员就切回底板。
        // 同台的几块要一起在组里。
        let ids = (groupExisting ? apps.map(\.id) : isFocusing ? paneIDs : []).filter { $0 != target } + [target]
        groupExisting = false
        let members = ids.compactMap { id -> StageGrouper.Member? in
            guard let snapshot = snapshots[id], let window = snapshot.window, id == target || !window.isMinimized,
                  let app = NSRunningApplication(processIdentifier: snapshot.pid),
                  !AX.bool(window.ref.element, "AXFullScreen"),
                  let number = AX.windowID(window.ref.element), confirmedWindow(for: snapshot.pid) != number else { return nil }
            return StageGrouper.Member(app: app, window: window.ref.element, id: number)
        }
        guard !members.isEmpty else { return false }
        joinStage(members, target: target, host: host, restoring: false)
        return true
    }

    /// 只有原组中由本应用隐藏、且能被当前窗口完全遮住的单窗口成员可以参与恢复。
    private func hiddenMember(under current: StageGrouper.Member) async -> StageGrouper.Member? {
        let front = current.app
        guard front.isActive, let frame = AX.frame(current.window) else { return nil }
        for entry in apps {
            guard !Task.isCancelled, front.isActive else { return nil }
            guard let pid = entry.pid, let id = grouped[pid], let original = hiddenByUs[pid]?.window,
                  original.number == id, original.isSingleStandardWindow,
                  let app = NSRunningApplication(processIdentifier: pid), app.isHidden else { continue }
            let ref = await Task.detached(priority: .userInitiated) { () -> AXRef? in
                let windows = AX.elements(AX.application(pid), kAXWindowsAttribute)
                guard windows.count <= 1, let window = windows.first ?? original.windowWhileHidden(),
                      AX.windowID(window) == id, !AX.bool(window, kAXModalAttribute),
                      !AX.bool(window, kAXMinimizedAttribute), !AX.bool(window, "AXFullScreen"),
                      let bounds = AX.frame(window), app.isHidden, front.isActive else { return nil }
                // 共享布局可能在隐藏期间移动过，先在后台对齐并复核应用实际接受的尺寸。
                if !frame.contains(bounds) {
                    AX.setFrame(frame, of: window)
                    guard let aligned = AX.frame(window), frame.contains(aligned) else { return nil }
                }
                return AXRef(element: window)
            }.value
            if let ref { return StageGrouper.Member(app: app, window: ref.element, id: id) }
        }
        return nil
    }

    /// 独立缩略图的最小化标记不可靠。先在后台统一对齐并还原，再让系统展开窗口。
    private func restoreInBackground(_ member: StageGrouper.Member, target: String,
                                     host: NSPanel) async -> StageGrouper.Member {
        let app = member.app
        let pid = app.processIdentifier
        guard !Task.isCancelled, StageGrouper.enabled, grouped[pid] == nil, snapshots[target]?.pid == pid,
              var window = snapshots[target]?.window,
              window.isSingleStandardWindow, window.minimizeButton != nil, window.number == member.id,
              member.aloneInStrip(host: host) else { return member }
        hide([pid])
        defer {
            // 取消可能发生在隐藏通知到达前，也要配对恢复本次隐藏的应用。
            if hiddenByUs.removeValue(forKey: pid) != nil, app.isHidden || Task.isCancelled { app.unhide() }
        }
        for _ in 0..<20 {
            try? await Task.sleep(nanoseconds: 16_000_000)
            guard !Task.isCancelled, !app.isTerminated, StageGrouper.enabled else { return member }
            guard app.isHidden, let ref = window.windowWhileHidden() else { continue }
            let frame = sharedFrame(for: window, id: target)
            if AX.frame(ref) != frame { AX.setFrame(frame, of: ref) }
            AX.setBool(false, kAXMinimizedAttribute, of: ref)
            // 微信隐藏时会重新创建辅助功能对象，后续合组和定位必须使用同一份引用。
            window.ref = AXRef(element: ref)
            snapshots[target] = AppSnapshot(bundleID: target, pid: pid, window: window)
            // 还原窗口可能异步解除隐藏。提前 unhide 会让窗口先出现在台前再退回缩略图。
            for _ in 0..<20 {
                if !app.isHidden || Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            return StageGrouper.Member(app: app, window: ref, id: member.id)
        }
        return member
    }

    private func joinStage(_ members: [StageGrouper.Member], target: String, host: NSPanel, restoring: Bool) {
        beginStageOperation()
        if mode == .hidden { setMode(.standalone) }
        if !restoring { stageParticipants.formUnion(grouped.keys) }
        stageParticipants.formUnion(members.map { $0.app.processIdentifier })
        stageTask = Task { @MainActor in
            let permitted = Set(members.map(\.id)).union(grouped.values)
            var other: StageGrouper.Member?
            if restoring, let current = members.first { other = await hiddenMember(under: current) }
            var joining = members
            if !restoring, let pid = snapshots[target]?.pid,
               let index = joining.firstIndex(where: { $0.app.processIdentifier == pid }) {
                joining[index] = await restoreInBackground(joining[index], target: target, host: host)
            }
            await StageGrouper.join(joining, host: host, permitted: permitted, restoring: restoring, preserving: other)
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            let cancelled = Task.isCancelled || (restoring && !stageParticipants.contains(front ?? 0))
            // 用户中途切走时保留原记录，回来后仍可识别同一对窗口。
            guard !cancelled, refreshGroup(on: host, restoring: restoring ? members.first : nil) else {
                finishStageOperation()
                return
            }
            let failed = members.compactMap { item in
                confirmedWindow(for: item.app.processIdentifier) == item.id || item.app.isTerminated ? nil : item.app.localizedName
            }
            finishStageOperation()
            guard pendingWindow == nil else { return }
            if let deferredActivation, deferredActivation != target { activate(deferredActivation) }
            else if !stageEnabled || snapshots[target].flatMap({ confirmedWindow(for: $0.pid) }) != nil {
                switchTo(target, allowGrouping: false)
            } else if let current = activeID, let snapshot = snapshots[current], confirmedWindow(for: snapshot.pid) != nil {
                switchTo(current, allowGrouping: false)
            } else {
                reconcileActive()
            }
            if !failed.isEmpty && stageEnabled {
                delegate?.stitchShowNotice("请将「\(failed.joined(separator: "、"))」拖到侧栏完成合组")
            }
        }
    }

    private func beginStageOperation() {
        requestedID = nil
        deferredActivation = nil
        stageParticipants = [ProcessInfo.processInfo.processIdentifier]
        if let front = NSWorkspace.shared.frontmostApplication { stageParticipants.insert(front.processIdentifier) }
        stopFollowing()
        delegate?.stitchDidChange()
    }

    private func finishStageOperation() {
        stageTask = nil
        removingID = nil
        stageParticipants.removeAll()
        updateStageMode()
        delegate?.stitchDidChange()
        scan()
    }

    /// 先按原窗口编号在后台对齐并还原，直接显示整个应用可能让旧窗口盖到前台。
    private func revealForRemoval(_ app: NSRunningApplication, number: Int) {
        guard app.isHidden else { return }
        let pid = app.processIdentifier
        if let snapshot = hiddenByUs[pid], var original = snapshot.window, original.number == number {
            let valid = AX.windowID(original.ref.element) == number
            if let window = valid ? original.ref.element : original.windowWhileHidden() {
                if let frame = clientFrame, AX.frame(window) != frame { AX.setFrame(frame, of: window) }
                AX.setBool(false, kAXMinimizedAttribute, of: window)
                // 接管焦点时复用找回的窗口，避免对已失效的引用发起重开请求。
                original.ref = AXRef(element: window)
                snapshots[snapshot.bundleID] = AppSnapshot(bundleID: snapshot.bundleID, pid: pid, window: original)
            }
        }
        app.unhide()
    }

    /// 移除当前窗口时，先让下一个同组窗口在它下方就位，避免系统露出空底板。
    private func prepareNextWindow(after id: String, host: NSPanel) {
        guard activeID == id, let next = apps.first(where: { $0.id != id && canShow($0) }),
              let pid = snapshots[next.id]?.pid, let number = confirmedWindow(for: pid),
              let original = hiddenByUs[pid]?.window, original.number == number, original.isSingleStandardWindow,
              let app = NSRunningApplication(processIdentifier: pid), app.isHidden else { return }
        revealForRemoval(app, number: number)
        host.order(.below, relativeTo: number)
    }

    /// 系统确认分离后再更新托管列表，整个操作期间禁止自动合组。
    private func detachFromStage(_ id: String, app: NSRunningApplication, host: NSPanel) {
        let pid = app.processIdentifier
        let window = hiddenByUs[pid]?.window ?? snapshots[id]?.window
        let number = grouped[pid] ?? window?.number
        let hidden = app.isHidden
        rememberCurrentSize()
        removingID = id
        beginStageOperation()
        stageParticipants.insert(pid)
        stageParticipants.formUnion(grouped.keys)
        stageTask = Task { @MainActor in
            let detached = await StageGrouper.detach(app, id: number, host: host) {
                if let number { self.revealForRemoval(app, number: number) }
                self.prepareNextWindow(after: id, host: host)
            }
            guard scanTimer?.isValid == true else { return }
            let cancelled = Task.isCancelled
            if !detached {
                if hidden && !app.isHidden && !app.isActive { app.hide() }
            } else {
                grouped.removeValue(forKey: pid)
                hiddenByUs.removeValue(forKey: pid)
                removeFromList(id, restoreFocus: !cancelled)
            }
            finishStageOperation()
            guard !cancelled else { return }
            if let target = deferredActivation {
                activate(target)
            } else {
                reconcileActive()
            }
            if !detached {
                delegate?.stitchShowNotice("未能确认窗口已移出台前调度分组，已保留在侧栏")
            }
        }
    }

    // MARK: - 位置同步

    func titleCandidate(pid: pid_t, point: CGPoint) -> AXRef? {
        guard mode == .stitched, !isSwitching, !isGrouping, !isDraggingHost,
              let activeID, followedID == activeID, let snapshot = snapshots[activeID], snapshot.pid == pid,
              let frame = isFocusing ? paneFrames[activeID] : clientFrame,
              frame.contains(point), point.y - frame.minY < 64 else { return nil }
        return snapshot.window?.ref
    }

    func toggleZoom(window: AXRef) {
        guard mode == .stitched, !isSwitching, !isGrouping, !isDraggingHost, let frame = clientFrame,
              let activeID, followedID == activeID, let snapshot = snapshots[activeID],
              NSWorkspace.shared.frontmostApplication?.processIdentifier == snapshot.pid,
              let current = snapshot.window, CFEqual(window.element, current.ref.element) else { return }
        let screen = Screens.visibleAXFrame(containing: frame)
        let target = fitted(Metrics.layout.toggleZoom(frame, in: screen, restoring: &restoreFrame))
        guard target != frame else { return }
        if isFocusing { return relayout(in: target) }
        // 切换应用时沿用最终的布局，中间帧只负责显示。
        sharedOrigin = target.origin
        clientFrame = target
        lastMove = ProcessInfo.processInfo.systemUptime
        follow.zoom(from: frame, to: target, animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func handleFollow(_ event: FollowLoop.Event) {
        // 等待新窗口时仍跟随当前窗口，直到真正移交焦点。
        guard requestedID == nil, mode == .stitched, followedID == activeID else { return }
        switch event {
        case .zooming(let frame):
            delegate?.stitchApplyHost(mode: .stitched, frame: host(for: frame), dragging: false)
        case .moved(let frame, let dragging) where isFocusing:
            paneMoved(to: frame, dragging: dragging)
        case .settled(let frame) where isFocusing:
            paneSettled(at: frame)
        case .minimized where isFocusing, .lost where isFocusing:
            guard pendingWindow == nil, let activeID else { return }
            paneLeft(activeID)
            scan()
        case .moved(let frame, let dragging):
            sharedOrigin = frame.origin
            clientFrame = frame
            lastMove = ProcessInfo.processInfo.systemUptime
            applyHost(dragging: dragging)
        case .settled(let frame):
            guard !isDraggingHost, frame == clientFrame else { return }
            guard !fitClient(from: frame) else { return }
            rememberCurrentSize()
        case .minimized:
            guard pendingWindow == nil else { return }
            hideHost()
        case .lost:
            guard pendingWindow == nil else { return }
            // 窗口已关闭。重新扫描会判断是换了窗口还是整个关闭。
            hideHost()
            scan()
        }
    }

    func beginHostDrag() {
        guard mode == .stitched, requestedID == nil, let activeID, followedID == activeID,
              let window = snapshots[activeID]?.window else { return }
        hostDrag = (window.ref, LatestFrame())
        follow.boost()
    }

    /// 拖动底板时只向应用写入最新位置。底板跟随应用的实际移动，慢写入不会挡住位置采样。
    func dragHost(toAppKit frame: CGRect) {
        guard let hostDrag, requestedID == nil else { return }
        var origin = Metrics.layout.client(in: Screens.toAX(frame)).origin
        if isFocusing, let focusAnchor {
            origin.x += focusAnchor.frame.minX - focusAnchor.area.minX
            origin.y += focusAnchor.frame.minY - focusAnchor.area.minY
        }
        guard hostDrag.positions.offer(origin) else { return }
        actionQueue.async {
            guard let point = hostDrag.positions.take() else { return }
            AX.setPosition(point, of: hostDrag.window.element)
        }
    }

    func endHostDrag() {
        guard isDraggingHost else { return }
        hostDrag = nil
        actionQueue.async { [follow] in follow.boost() }
    }

    func screensChanged() {
        guard mode == .stitched, let clientFrame else { return }
        if isFocusing { relayout(in: fitted(clientFrame)) } else { fitClient(from: clientFrame) }
    }

    /// 刚调完大小就切换时，跟随循环可能还没发出停止移动的通知。
    private func rememberCurrentSize() {
        guard !isFocusing, mode == .stitched, followedID == activeID, let size = clientFrame?.size,
              let known = knownSize, size != known,
              let activeID, let window = snapshots[activeID]?.window,
              !AX.bool(window.ref.element, "AXFullScreen") else { return }
        knownSize = size
        preferences.sharedWindowSize = size
        save()
    }

    @discardableResult
    private func fitClient(from frame: CGRect) -> Bool {
        guard let activeID, let window = snapshots[activeID]?.window else { return false }
        let target = fitted(frame)
        guard !target.isClose(to: frame, within: 1) else { return false }
        actionQueue.async { AX.setFrame(target, of: window.ref.element) }
        follow.boost()
        return true
    }

    private func host(for client: CGRect) -> CGRect {
        Metrics.layout.host(around: client)
    }

    private func fitted(_ client: CGRect) -> CGRect {
        // 太小的窗口放不下侧栏，先放大到最小尺寸。
        let client = CGRect(
            origin: client.origin,
            size: CGSize(width: max(client.width, Metrics.minClient.width), height: max(client.height, Metrics.minClient.height))
        )
        return Metrics.layout.fit(client, in: Screens.visibleAXFrame(containing: client))
    }

    // MARK: - 同台

    var focus: FocusLayout? { preferences.focus }
    private var paneIDs: [String] { focus?.ids ?? [] }

    /// 各块的位置，以主屏左上角为原点。
    var paneFrames: [String: CGRect] {
        guard isFocusing, let focus, let focusArea else { return [:] }
        return focus.frames(in: focusArea, minimums: minimums)
    }

    var focusSeams: [FocusLayout.Seam: CGRect] {
        guard isFocusing, let focus, let focusArea else { return [:] }
        return focus.seams(in: focusArea, minimums: minimums)
    }

    private var paneNumbers: Set<Int> {
        Set(paneIDs.compactMap { snapshots[$0]?.window }.compactMap { AX.windowID($0.ref.element) ?? $0.number })
    }

    private var lowestPane: Int? {
        guard isFocusing, let focusArea else { return nil }
        return StageGrouper.lowest(of: paneNumbers, in: focusArea)
    }

    /// 当前应用离开后接替它的应用，同台时先从其余几块里选。
    private var nextApp: HostedApp? {
        let panes = isFocusing ? apps.filter { paneIDs.contains($0.id) } : []
        return panes.first(where: canShow) ?? apps.first(where: canShow)
    }

    func dragPlace(for id: String, at point: CGPoint) -> DragPlace {
        guard mode == .stitched, let clientFrame else { return .desktop }
        let point = Screens.toAX(CGRect(origin: point, size: .zero)).origin
        guard host(for: clientFrame).contains(point) else { return .desktop }
        guard let drop = drop(id, at: point) else { return .stay }
        return .stage(hint: drop.kind.hint, zone: drop.zone)
    }

    private func drop(_ id: String, at point: CGPoint) -> FocusLayout.Drop? {
        guard mode == .stitched, !isSwitching, !isGrouping, let clientFrame, let activeID else { return nil }
        let layout = isFocusing ? focus : FocusLayout(activeID)
        return layout?.drop(id, at: point, in: clientFrame)
    }

    /// 把侧栏图标放进内容区。
    func placeOnStage(_ id: String, at point: CGPoint) {
        guard let drop = drop(id, at: Screens.toAX(CGRect(origin: point, size: .zero)).origin) else { return }
        if drop.kind == .swap {
            preferences.focus = drop.layout
            return relayout()
        }
        lastPlaced = id
        enterFocus(drop.layout, showing: id)
    }

    /// 在同台和只看一个之间切换。
    func toggleFocus() {
        guard !isGrouping, !isSwitching, let focus else { return }
        if isFocusing {
            endFocus()
            save()
            return showPanes()
        }
        let missing = apps.filter { focus.ids.contains($0.id) && !canShow($0) }
        guard missing.isEmpty else {
            delegate?.stitchShowNotice("先打开「\(missing.map(\.name).joined(separator: "、"))」，再回到同台")
            return
        }
        lastPlaced = nil
        enterFocus(focus, showing: activeID.flatMap { focus.ids.contains($0) ? $0 : nil } ?? focus.ids[0])
    }

    private func enterFocus(_ layout: FocusLayout, showing id: String) {
        rememberCurrentSize()
        if !isFocusing || focusArea == nil {
            // 在当前窗口的范围内平分，窗口的大小和位置不变。
            focusArea = clientFrame ?? activeID.flatMap { snapshots[$0]?.window }.map { sharedFrame(for: $0, id: nil) }
                ?? delegate.map { Metrics.layout.client(in: Screens.toAX($0.stitchPanel.frame)) }
        }
        focusArea = focusArea.map { roomy($0, for: layout) }
        isFocusing = true
        watchPanes()
        preferences.focus = layout
        save()
        delegate?.stitchDidChange()
        activate(id)
    }

    /// 内容区太小时放大到每一块都不小于下限。
    private func roomy(_ area: CGRect, for layout: FocusLayout) -> CGRect {
        let least = layout.smallest(minimums)
        guard area.width < least.width || area.height < least.height else { return area }
        return fitted(CGRect(origin: area.origin, size: CGSize(width: max(area.width, least.width), height: max(area.height, least.height))))
    }

    /// 只看一个和同台共用一个窗口，大小和位置始终一致。
    private func shareFocusArea() {
        guard let focusArea else { return }
        sharedOrigin = focusArea.origin
        preferences.sharedWindowSize = focusArea.size
    }

    private func endFocus() {
        shareFocusArea()
        isFocusing = false
        focusArea = nil
        focusAnchor = nil
        shownPanes = [:]
        paneSizes = [:]
        stray = nil
        missingPanes = [:]
        watchTimer?.invalidate()
        watchTimer = nil
    }

    /// 从排列里去掉一个应用。只剩一个时结束同台。
    private func forgetPane(_ id: String) {
        guard var layout = focus, layout.ids.contains(id) else { return }
        layout.remove(id)
        missingPanes[id] = nil
        shownPanes[id] = nil
        preferences.focus = layout.isShared ? layout : nil
        if !layout.isShared, isFocusing { endFocus() }
        save()
    }

    /// 同台时选中不在台上的应用，换掉当前这块。
    private func replacePane(with id: String) {
        guard isFocusing, var layout = focus, !layout.ids.contains(id), apps.contains(where: { $0.id == id }) else { return }
        layout.replace(activeID.flatMap { layout.ids.contains($0) ? $0 : nil } ?? layout.ids[0], with: id)
        lastPlaced = id
        preferences.focus = layout
        save()
        delegate?.stitchDidChange()
    }

    /// 从同台中收起一块，应用仍留在侧栏。
    func removePane(_ id: String) {
        guard isFocusing, !isGrouping, !isSwitching, let layout = focus, layout.ids.contains(id) else { return }
        var rest = layout
        rest.remove(id)
        forgetPane(id)
        delegate?.stitchDidChange()
        // 先把焦点交给别的块再隐藏，否则系统会切到组外的应用。
        if activeID == id { activate(rest.ids[0]) } else { showPanes() }
    }

    /// 某一块关闭、退出或被用户最小化，其余的补上它的位置。
    private func paneLeft(_ id: String) {
        guard isFocusing, var rest = focus, rest.ids.contains(id) else { return }
        rest.remove(id)
        forgetPane(id)
        let next = rest.ids[0], wasActive = activeID == id
        if wasActive { activeID = next }
        showPanes()
        delegate?.stitchDidChange()
        // 前台停在没有窗口的应用上时，台前调度会把整组收走。用户刚才就在这里，焦点交给旁边那块。
        if wasActive, CACurrentMediaTime() - paneFrontTime < 0.6 { activate(next) }
    }

    /// 关闭窗口没有统一的通知，有的应用只是把窗口藏起来。直接看窗口还在不在屏幕上，消失后马上补位。
    private func watchPanes() {
        guard watchTimer == nil else { return }
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkPanes() }
        }
        RunLoop.main.add(timer, forMode: .common)
        watchTimer = timer
    }

    private func checkPanes() {
        guard isFocusing, mode == .stitched, !isSwitching, !isGrouping, let host = delegate?.stitchPanel else { return }
        let numbers = Dictionary(uniqueKeysWithValues: paneIDs.compactMap { id in
            snapshots[id]?.window.flatMap { $0.number ?? AX.windowID($0.ref.element) }.map { (id, $0) }
        })
        let visible = StageGrouper.onScreen(Set(numbers.values).union([host.windowNumber]))
        // 切到其他桌面空间时底板也不在；收进台前调度的缩略图时底板会缩小，有几块也不再显示。都不是窗口关闭。
        guard let place = visible[host.windowNumber], place.isClose(to: Screens.toAX(host.frame), within: 4) else {
            return missingPanes = [:]
        }
        shownPanes = shownPanes.filter { paneIDs.contains($0.key) }
        if let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, paneIDs.contains(where: { snapshots[$0]?.pid == front }) {
            paneFrontTime = CACurrentMediaTime()
        }
        for id in paneIDs {
            if let number = numbers[id], visible[number] != nil {
                shownPanes[id] = number
                missingPanes[id] = nil
            } else if shownPanes[id] != nil {
                missingPanes[id, default: 0] += 1
            }
        }
        checkStrays(visible, numbers: numbers)
        guard let id = missingPanes.first(where: { $0.value == 2 })?.key else { return }
        findWindow(for: id)
    }

    /// 拖边框改大小时系统不会激活那个应用，跟随循环只看当前这块，其他几块在这里核对。
    private func checkStrays(_ visible: [Int: CGRect], numbers: [String: Int]) {
        guard !isResizing, !isAdjustingPane, !isDraggingHost, let layout = focus, let area = focusArea else { return }
        let isPressed = NSEvent.pressedMouseButtons & 1 != 0
        if let stray {
            guard let number = numbers[stray.id], let frame = visible[number] else { return self.stray = nil }
            var next = stray.layout
            let grown = next.adopt(frame, for: stray.id, in: stray.area)
            preferences.focus = next
            guard isPressed else {
                self.stray = nil
                mover.finishResizing()
                return relayout(in: fitted(grown))
            }
            focusArea = grown
            clientFrame = grown
            applyHost()
            for (id, pane) in paneFrames where id != stray.id {
                if let window = snapshots[id]?.window?.ref { mover.resize(id, window: window, to: pane) }
            }
        } else if isPressed {
            // 只认大小变了的，位置变化由点击激活后的跟随处理。
            for (id, wanted) in paneFrames where id != activeID {
                guard let number = numbers[id], let frame = visible[number], let settled = paneSizes[id],
                      abs(frame.width - settled.width) > 3 || abs(frame.height - settled.height) > 3,
                      !frame.isClose(to: wanted, within: 3) else { continue }
                stopFollowing()
                stray = (id, layout, area)
                return
            }
        } else {
            paneSizes = numbers.compactMapValues { visible[$0]?.size }
        }
    }

    /// 应用可能只是换了一个窗口，或者还有别的窗口可用。没有时才让出位置。
    private func findWindow(for id: String) {
        guard let old = snapshots[id] else { return paneLeft(id) }
        let closed = shownPanes[id]
        scanQueue.async { [weak self] in
            let found = AppScanner.snapshots(of: [AppScanner.Target(bundleID: id, pid: old.pid, current: nil)]).first
            let number = found?.window.flatMap { $0.number }
            let isUsable = found?.window?.isMinimized == false && number != closed
            DispatchQueue.main.async {
                guard let self, self.isFocusing, self.paneIDs.contains(id), self.missingPanes[id] != nil else { return }
                guard isUsable, let found, let number, StageGrouper.onScreen([number])[number] != nil else { return self.paneLeft(id) }
                self.snapshots[id] = found
                self.shownPanes[id] = nil
                self.missingPanes[id] = nil
                self.showPanes()
            }
        }
    }

    /// 按当前的排列重新摆放，不改变焦点。
    private func showPanes() {
        guard let activeID, let snapshot = snapshots[activeID] else { return }
        if let window = snapshot.window, hiddenByUs[snapshot.pid] == nil { alignWindow(window) } else { activate(activeID) }
        // 回到只看一个时先收起其余几块，底板缩小后不会露出它们。焦点已在当前应用上，系统不会切走。
        if !isFocusing, NSWorkspace.shared.frontmostApplication?.processIdentifier == snapshot.pid {
            if stageEnabled { hideOtherMembers(except: snapshot.pid) } else { hide(apps.filter { $0.id != activeID }.compactMap(\.pid)) }
        }
        delegate?.stitchDidChange()
    }

    private func relayout(in area: CGRect? = nil) {
        guard isFocusing else { return }
        if let area = area ?? focusArea { focusArea = focus.map { roomy(area, for: $0) } ?? area }
        shareFocusArea()
        save()
        showPanes()
    }

    /// 摆好每一块。已经到位的不写入，稍后核对应用实际接受的尺寸。
    private func arrangePanes() {
        guard let layout = focus, let area = focusArea else { return }
        let frames = paneFrames
        let panes = layout.ids.compactMap { id -> (id: String, app: NSRunningApplication, window: AppWindow, isHidden: Bool, frame: CGRect)? in
            guard let snapshot = snapshots[id], let frame = frames[id],
                  let app = NSRunningApplication(processIdentifier: snapshot.pid) else { return nil }
            let hidden = hiddenByUs.removeValue(forKey: snapshot.pid)
            if hidden != nil { shownPanes[id] = nil }
            guard let window = hidden?.window ?? snapshot.window else { return nil }
            return (id, app, window, hidden != nil, frame)
        }
        actionQueue.async { [weak self] in
            // 各应用互不等待，慢的不会拖住其他几块。
            DispatchQueue.concurrentPerform(iterations: panes.count) { index in
                let pane = panes[index]
                // 先在隐藏时摆好，显示出来就在自己的位置上。
                let window = pane.isHidden ? pane.window.windowWhileHidden() ?? pane.window.ref.element : pane.window.ref.element
                if AX.frame(window) != pane.frame { AX.setFrame(pane.frame, of: window) }
                if pane.isHidden { pane.app.unhide() }
            }
            // 有些应用分步调整大小，停稳后读到的才是它的最小尺寸。等待时不占用切换队列。
            DispatchQueue.global(qos: .userInitiated).asyncAfter(deadline: .now() + 0.2) {
                let actual = Dictionary(uniqueKeysWithValues: panes.compactMap { pane in
                    AX.frame(pane.window.ref.element).map { (pane.id, $0.size) }
                })
                DispatchQueue.main.async { self?.checkMinimums(actual, expected: frames, layout: layout, area: area) }
            }
        }
    }

    /// 应用不肯缩小时，从旁边让出空间。整个屏幕都放不下就撤回刚放上来的那一个。
    private func checkMinimums(_ actual: [String: CGSize], expected: [String: CGRect], layout: FocusLayout, area: CGRect) {
        guard isFocusing, focus == layout, focusArea == area, !isAdjustingPane, !isResizing, !isGrouping else { return }
        var next = minimums
        for (id, size) in actual {
            guard let wanted = expected[id]?.size else { continue }
            if size.width > wanted.width + 4 { next[id, default: .zero].width = size.width }
            if size.height > wanted.height + 4 { next[id, default: .zero].height = size.height }
        }
        guard next != minimums else { return }
        minimums = next
        let needed = layout.minimum(minimums)
        let grown = CGRect(origin: area.origin, size: CGSize(width: max(area.width, needed.width), height: max(area.height, needed.height)))
        let fit = fitted(grown)
        if fit.width < needed.width || fit.height < needed.height {
            let name = apps.first { $0.id == lastPlaced }?.name
            delegate?.stitchShowNotice(name.map { "屏幕放不下「\($0)」" } ?? "屏幕放不下这几个应用")
            if let lastPlaced, layout.ids.contains(lastPlaced) { return removePane(lastPlaced) }
        }
        relayout(in: fit)
    }

    /// 没有开启台前调度时，系统只把当前这块带到前面，其余的由这里提上来。
    private func raiseCoveredPanes(front: pid_t?) {
        guard !stageEnabled, let focusArea, let activeID, let active = snapshots[activeID], active.pid == front else { return }
        let panes = paneIDs.compactMap { snapshots[$0] }
        guard StageGrouper.isCovered(paneNumbers, by: Set(panes.map(\.pid) + [getpid()]), in: focusArea) else { return }
        let windows = (panes.filter { $0.pid != active.pid } + [active]).compactMap { $0.window?.ref }
        actionQueue.async { windows.forEach { AX.raise($0.element) } }
    }

    private func paneMoved(to frame: CGRect, dragging: Bool) {
        lastMove = ProcessInfo.processInfo.systemUptime
        if NSEvent.pressedMouseButtons & 1 != 0 { isAdjustingPane = true }
        guard isAdjustingPane, let focusAnchor, let focus else {
            // 不是用户拖动，多半是正在摆放。
            focusAnchor = focusArea.map { (frame, $0) }
            return
        }
        // 应用用自己的方式改了大小，其他几块跟着变。松手后再按各自的下限对齐。
        if paneResize != nil || !frame.isClose(to: CGRect(origin: frame.origin, size: focusAnchor.frame.size), within: 1) {
            let start = paneResize ?? (focus, focusAnchor.area)
            paneResize = start
            var layout = start.layout
            guard let activeID else { return }
            focusArea = layout.adopt(frame, for: activeID, in: start.area)
            preferences.focus = layout
            clientFrame = focusArea
            applyHost()
            for (id, pane) in paneFrames where id != activeID {
                if let window = snapshots[id]?.window?.ref { mover.resize(id, window: window, to: pane) }
            }
            return
        }
        let area = focusAnchor.area.offsetBy(dx: frame.minX - focusAnchor.frame.minX, dy: frame.minY - focusAnchor.frame.minY)
        guard area != focusArea else { return applyHost(dragging: dragging) }
        focusArea = area
        clientFrame = area
        applyHost(dragging: dragging)
        for (id, pane) in focus.frames(in: area, minimums: minimums) where id != activeID {
            if let window = snapshots[id]?.window?.ref { mover.move(id, window: window, to: pane.origin) }
        }
    }

    private func paneSettled(at frame: CGRect) {
        guard !isDraggingHost, isAdjustingPane, let focusAnchor, let activeID, let area = focusArea else { return }
        isAdjustingPane = false
        if paneResize != nil {
            paneResize = nil
            mover.finishResizing()
            // 用户能缩到的尺寸说明原来记的最小值已经不准。
            if let known = minimums[activeID], frame.width < known.width || frame.height < known.height { minimums[activeID] = nil }
            relayout(in: fitted(area))
        } else if frame.origin != focusAnchor.frame.origin {
            // 快速甩动后其他几块可能还差一点，停下来时再对齐一次。
            relayout(in: fitted(area))
        }
    }

    /// 正在拖动缝或外框，几块一起实时变化。
    var isResizing: Bool { resizing != nil }

    /// `receiver` 是指针下的窗口，被其他窗口挡住时不接管。
    func beginResize(at point: CGPoint, receiver: Int) -> Bool {
        guard isFocusing, mode == .stitched, !isSwitching, !isGrouping, let focus, let focusArea,
              receiver == delegate?.stitchPanel.windowNumber || paneNumbers.contains(receiver),
              let grip = focus.grip(at: point, in: focusArea, minimums: minimums) else { return false }
        resizing = (grip, focus, focusArea, point)
        resizePoint = point
        // 停止跟随，避免把写入的尺寸当成用户调整。
        stopFollowing()
        mover.onLimit = { [weak self] id, size in
            guard let self, self.isResizing else { return }
            let known = self.minimums[id] ?? .zero
            self.minimums[id] = CGSize(width: max(known.width, size.width), height: max(known.height, size.height))
            self.resize(to: self.resizePoint)
        }
        return true
    }

    /// 每次都从按下时的状态算起，来回拖动不会累积误差。
    func resize(to point: CGPoint) {
        guard let resizing else { return }
        resizePoint = point
        let next = resizing.layout.pulled(
            resizing.grip, by: CGVector(dx: point.x - resizing.start.x, dy: point.y - resizing.start.y), in: resizing.area,
            limit: Metrics.layout.client(in: Screens.visibleAXFrame(containing: resizing.area)), minimums: minimums
        )
        preferences.focus = next.layout
        focusArea = next.area
        clientFrame = next.area
        applyHost()
        resizePanes()
    }

    func endResize() {
        guard resizing != nil else { return }
        resizing = nil
        mover.finishResizing()
        relayout()
    }

    private func resizePanes() {
        for (id, frame) in paneFrames {
            if let window = snapshots[id]?.window?.ref { mover.resize(id, window: window, to: frame) }
        }
    }

    // MARK: - 应用列表

    /// 加入并切换到该应用；未运行时会启动它。
    /// `opening` 为否时只加入侧栏，不切换过去。
    func add(_ url: URL, dropped: AXRef? = nil, opening: Bool = true, at index: Int? = nil) {
        guard let bundleID = Bundle(url: url)?.bundleIdentifier else {
            delegate?.stitchShowNotice("无法识别这个应用")
            return
        }
        guard bundleID != Bundle.main.bundleIdentifier else { return }
        if dropped != nil, mode == .standalone, let host = dropHost {
            let content = Metrics.layout.client(in: Screens.toAX(host.frame))
            sharedOrigin = content.origin
            if preferences.sharedWindowSize == nil { preferences.sharedWindowSize = content.size }
        }
        if !apps.contains(where: { $0.id == bundleID }) {
            let entry = HostedAppEntry(bundleID: bundleID, path: url.path)
            let app = HostedApp(entry: entry, name: Self.displayName(url.path))
            apps.insert(app, at: min(index ?? apps.count, apps.count))
            save()
            delegate?.stitchDidChange()
        }
        guard opening else { return }
        requestedID = nil
        pendingWindow = nil
        if isGrouping {
            deferredActivation = bundleID
        } else if AppScanner.runningApps().contains(where: { $0.bundleIdentifier == bundleID }) {
            pendingWindow = .locating(bundleID, dropped: dropped)
            scan()
        } else {
            activate(bundleID)
        }
    }

    /// 在当前台前放下，只解除托管，保留系统分组和窗口尺寸。
    func releaseToDesktop(_ id: String, at point: CGPoint) {
        guard !isGrouping else { return }
        guard let item = snapshots[id], NSRunningApplication(processIdentifier: item.pid) != nil else {
            removeFromList(id, restoreFocus: true)
            return
        }
        let wasActive = activeID == id
        if wasActive {
            rememberCurrentSize()
            // 先停止跟随，避免底板和共用位置一起被拖到桌面。
            stopFollowing()
            activeID = nil
            clientFrame = nil
        }
        grouped.removeValue(forKey: item.pid)
        removeFromList(id, restoreFocus: false)
        if wasActive {
            if let next = nextApp, let snapshot = snapshots[next.id], let window = snapshot.window {
                activeID = next.id
                hiddenByUs.removeValue(forKey: snapshot.pid)
                NSRunningApplication(processIdentifier: snapshot.pid)?.unhide()
                alignWindow(window)
                delegate?.stitchDidChange()
            } else {
                setMode(.standalone)
            }
        }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }) else { return }
        let drop = Screens.toAX(CGRect(origin: point, size: .zero)).origin
        let visible = Screens.toAX(screen.visibleFrame)
        let target = AppScanner.Target(bundleID: id, pid: item.pid, current: item.window?.ref)
        actionQueue.async {
            guard let window = item.window ?? AppScanner.snapshots(of: [target]).first?.window else { return }
            let ref = window.ref.element
            guard let frame = AX.frame(ref), !AX.bool(ref, "AXFullScreen") else { return }
            if window.isMinimized { AX.setBool(false, kAXMinimizedAttribute, of: ref) }
            AX.setPosition(WindowDrag.desktopOrigin(at: drop, size: frame.size, visible: visible), of: ref)
            AX.raise(ref)
        }
    }

    /// 只移出窗口，不退出应用。
    func remove(_ id: String) {
        guard !isGrouping else {
            delegate?.stitchShowNotice("正在整理台前调度分组，请稍后再移出")
            return
        }
        updateStageMode()
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: id).filter { !$0.isTerminated }
        guard stageEnabled, !running.isEmpty else {
            removeFromList(id, restoreFocus: true)
            return
        }
        // 用户在开窗前取消加入时结束等待，后续开窗通知不能重新接管这个应用。
        if pendingWindow?.id == id, snapshots[id]?.window == nil,
           !running.contains(where: { hiddenByUs[$0.processIdentifier] != nil }) {
            removeFromList(id, restoreFocus: true)
            return
        }
        guard !isSwitching, let app = running.first(where: { $0.processIdentifier == snapshots[id]?.pid }),
              let host = delegate?.stitchPanel else {
            scan()
            delegate?.stitchShowNotice("正在确认窗口，请稍后再移出")
            return
        }
        detachFromStage(id, app: app, host: host)
    }

    private func removeFromList(_ id: String, restoreFocus: Bool) {
        apps.removeAll { $0.id == id }
        let wasPane = isFocusing && paneIDs.contains(id)
        forgetPane(id)
        defer { if wasPane, let activeID, activeID != id { showPanes() } }
        if pendingWindow?.id == id { pendingWindow = nil }
        if requestedID == id { requestedID = nil }
        if let pid = snapshots.removeValue(forKey: id)?.pid, hiddenByUs.removeValue(forKey: pid) != nil {
            NSRunningApplication(processIdentifier: pid)?.unhide()
        }
        save()
        if activeID == id {
            if restoreFocus { activateFallback() }
            else { activeID = nil; hideHost() }
        }
        delegate?.stitchDidChange()
    }

    func move(_ id: String, to index: Int) {
        apps.move(id: id, to: index)
        save()
        delegate?.stitchDidChange()
    }

    // MARK: - 设置

    private(set) lazy var updates = UpdateChecker { [weak self] in self?.updatesChanged() }

    func setChecksForUpdates(_ enabled: Bool) {
        preferences.checksForUpdates = enabled
        save()
        updates.setAutomatic(enabled)
        delegate?.stitchDidChange()
    }

    private(set) lazy var usage = UsageReporter(
        load: { [weak self] in self?.preferences.usagePing },
        save: { [weak self] ping in
            self?.preferences.usagePing = ping
            self?.save()
        }
    )

    /// 关闭时一并删除当天的标识。
    func setSharesUsage(_ enabled: Bool) {
        preferences.sharesUsage = enabled
        if !enabled { preferences.usagePing = nil }
        save()
        usage.setEnabled(enabled)
        delegate?.stitchDidChange()
    }

    private func updatesChanged() {
        delegate?.stitchDidChange()
        if let problem = updates.problem, case .available = updates.state { delegate?.stitchShowNotice(problem) }
    }

    func setTheme(_ theme: Theme) {
        preferences.theme = theme
        save()
        delegate?.stitchDidChange()
    }

    /// 修改侧栏第 `position` 个位置的快捷键，`nil` 表示清除。不能使用时返回原因，并保持原样。
    func setShortcut(_ shortcut: Shortcut?, at position: Int) -> String? {
        if let shortcut {
            switch shortcut.problem {
            case .needsModifier: return "需搭配 ⌘ ⌥ 或 ⌃"
            case .commonCommand: return "通用操作，不能占用"
            case nil: break
            }
            if let other = preferences.shortcuts.position(using: shortcut, except: position) { return "与第 \(other + 1) 个重复" }
            guard HotKeys.isAvailable(shortcut) else { return "系统已占用" }
        }
        preferences.shortcuts.set(shortcut, at: position)
        save()
        hotKeys.apply(preferences.shortcuts)
        return nil
    }

    func resetShortcuts() {
        preferences.shortcuts = .standard
        save()
        hotKeys.apply(preferences.shortcuts)
    }

    /// 录制快捷键期间，已有的快捷键暂时失效。
    func setRecordingShortcut(_ isRecording: Bool) {
        if isRecording { hotKeys.suspend() } else { hotKeys.resume() }
    }

    var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setOpensAtLogin(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }

    /// 看完或跳过开场引导后写入配置文件，之后不再出现。
    func finishFirstRun() { save() }

    private func save() {
        preferences.hostedApps = apps.map(\.entry)
        do {
            try file.write(preferences)
        } catch {
            delegate?.stitchShowNotice("设置保存失败：\(error.localizedDescription)")
        }
    }
}

@MainActor
enum Screens {
    private static var primaryHeight: CGFloat { NSScreen.screens.first?.frame.height ?? 0 }

    static func toAppKit(_ rect: CGRect) -> CGRect {
        rect.flipped(primaryHeight: primaryHeight)
    }

    static func toAX(_ rect: CGRect) -> CGRect {
        rect.flipped(primaryHeight: primaryHeight)
    }

    /// 与窗口重叠面积最大的屏幕；完全在屏幕外时取主屏。
    static func visibleAXFrame(containing rect: CGRect) -> CGRect {
        func overlap(_ screen: NSScreen) -> CGFloat {
            let area = toAX(screen.frame).intersection(rect)
            return area.isNull ? 0 : area.width * area.height
        }
        let best = NSScreen.screens.max { overlap($0) < overlap($1) }
        let screen = best.flatMap { overlap($0) > 0 ? $0 : nil } ?? NSScreen.screens.first
        return screen.map { toAX($0.visibleFrame) } ?? rect
    }
}
