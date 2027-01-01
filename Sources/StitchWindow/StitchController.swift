import AppKit
import ApplicationServices
import StitchWindowCore

enum HostMode: Equatable {
    /// 贴在应用窗口后面。
    case stitched
    /// 没有可贴合的窗口，独立显示引导内容。
    case standalone
    /// 底板单独停在台前调度的缩略图里，应用还隐藏着，点开后再合到一起。
    case parked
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
    /// 这个窗口的应用列表或尺寸变了，需要保存。
    func stitchSave()
    /// 用户正在使用这个窗口。
    func stitchDidFocus()
    /// 所有窗口里的应用。
    var stitchHostedIDs: [String] { get }
    /// 用户关掉了这个窗口里唯一的应用。
    func stitchDidEmpty()
    /// 应用已在另一个窗口里时由那边交出。返回真表示会自动移过来，不用再添加。
    func stitchTakeOver(_ id: String, dropped: Bool) -> Bool
}

/// 管理一个 StitchWindow 窗口里的应用。
@MainActor
final class StitchController {
    weak var delegate: StitchControllerDelegate?

    private(set) var apps: [HostedApp]
    private(set) var activeID: String?
    private(set) var isTrusted = AX.isTrusted
    private(set) var mode: HostMode = .standalone
    /// 这个窗口里的应用共用的尺寸，不含侧栏和外框。
    private var sharedWindowSize: CGSize?
    private var name: String?
    var entry: WindowEntry { WindowEntry(hostedApps: apps.map(\.entry), sharedWindowSize: sharedWindowSize, name: name) }

    let settings: AppSettings
    var preferences: Preferences { settings.preferences }
    var updates: UpdateChecker { settings.updates }
    private let scanQueue = DispatchQueue(label: "stitchwindow.scan", qos: .userInitiated)
    private let actionQueue = DispatchQueue(label: "stitchwindow.action", qos: .userInteractive)
    private lazy var follow = FollowLoop { [weak self] in self?.handleFollow($0) }

    private var snapshots: [String: AppSnapshot] = [:]
    /// 保留隐藏前的快照，后续扫描可能已无法枚举原窗口。
    private var hiddenByUs: [pid_t: AppSnapshot] = [:]
    /// 刚选中的窗口。之前启动的扫描仍指向上一扇，合并时以它为准。
    private var chosenWindow: (id: String, number: Int)?
    /// 使用过的窗口编号。它们叠在当前窗口后面，底板移动时要一起跟上，否则会露出来。
    /// 按最近使用排列，最后一个最近。关闭当前窗口后回到前一扇。
    private var stackedWindows: [Int] = []
    /// 已经出现过的窗口编号，按应用保存。不在其中的窗口显示出来时才算新开。
    private var knownWindows: [pid_t: Set<Int>] = [:]
    private lazy var watcher = WindowWatcher { [weak self] in self?.windowAppeared($1, of: $0, event: $2) }
    /// 正在等它显示的新窗口。同一扇窗口会先后触发几种通知。
    private var arriving: Set<Int> = []
    /// 刚收进来的窗口。有的应用显示后还会按内容改一次大小，不能当成用户的调整。
    private var holding: (window: AXRef, frame: CGRect, until: TimeInterval)?
    private let stackQueue = DispatchQueue(label: "stitchwindow.stack", qos: .userInteractive)
    private let stackFrame = LatestFrame<StackMove>()
    private struct StackMove: Sendable {
        let windows: [AXRef]
        let frame: CGRect
        let resizing: Bool
    }
    /// 刚切换到的窗口。应用被激活后可能自己提起另一扇，稳定之前以它为准。
    private var landed: (number: Int, time: TimeInterval)?
    private var lastSelection: (id: String, time: TimeInterval) = ("", 0)
    /// 当前应用窗口的实际位置。
    private var clientFrame: CGRect? {
        didSet { if clientFrame == nil { boxArea = nil } }
    }
    /// 当前窗口锁定了宽高比、放不满时，内容区的位置。为空表示窗口占满内容区。
    private var boxArea: CGRect?
    /// 内容区的位置。底板贴合它，后面叠着的窗口也与它对齐。
    private var contentFrame: CGRect? { boxArea ?? clientFrame }
    /// 当前窗口没有占满内容区时的位置。
    var boxedFrame: CGRect? { boxArea == nil ? nil : clientFrame }
    /// 不接受共用尺寸的窗口，按编号记下当时的内容区和它采用的大小。
    private var boxes: [Int: Box] = [:]
    private struct Box {
        let area: CGSize
        let size: CGSize
        /// 窗口确实收到过这个内容区的大小。只按比例推算的还要再请求一次。
        let isKnown: Bool
    }
    /// 用户正在拖动边框调整没有占满的窗口。
    private var isResizingBox = false
    /// 上次重新居中之前的位置。应用坚持不变时不再重试。
    private var lastRefit: CGRect?
    /// 切换时沿用的窗口左上角。
    private var sharedOrigin: CGPoint?
    /// 由本应用设定或首次读到的窗口大小。与它不同的大小才是用户调整的，需要记住。
    private var knownSize: CGSize?
    /// 底板正在跟随的应用。
    private var followedID: String?
    private var isScanning = false
    private var needsRescan = false
    /// `offset` 是窗口相对内容区左上角的位置。
    private var hostDrag: (window: AXRef, offset: CGPoint, positions: LatestFrame<CGPoint>)?
    private var isDraggingHost: Bool { hostDrag != nil }
    private var isDraggingWindow: Bool {
        isDraggingHost || (mode == .stitched && followedID != nil && NSEvent.pressedMouseButtons & 1 != 0)
    }
    private var lastMove: TimeInterval = 0
    private var lastRaise: TimeInterval = 0
    /// 底板和应用来到最前后要做的事。
    private var afterForward: (() -> Void)?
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
    /// 最近一次看到的是底板和应用同时在台前。中间经过调度中心或切到组外后就不再成立。
    private var wasTogether = false
    private var closeTimer: Timer?
    /// 当前窗口显示过的编号。显示过又消失才算关闭。
    private var shownWindow: Int?
    /// 已经在处理关闭的窗口。跟随循环随后也会报告它丢失，不能再收起底板。
    private var closingWindow: Int?
    private var missingCount = 0
    /// 当前应用最近一次在前台的时间。
    private var activeFrontTime: TimeInterval = 0
    /// 正在把整组收进缩略图，期间不调整底板的层级。
    private var isPuttingAway = false
    /// 用户最小化的应用。底板随它一起收起，并保留分组记录，等它回来再合到一起。
    private var minimizedPID: pid_t?
    private var groupExisting = false
    private var stageTask: Task<Void, Never>?
    private var removingID: String?
    private var deferredActivation: CycleStop?
    /// 最近一次选中的位置。切换还没完成时，循环切换从这里接着走。
    private var heading: CycleStop?
    private var stageParticipants: Set<pid_t> = []
    var isGrouping: Bool { !stageParticipants.isEmpty }
    private var didInitialScan = false
    /// 启动后先不出现，等用户切到其中的应用再显示。
    private var isWaiting = false
    /// 用户没有直接操作本进程的界面，系统不允许由它交接焦点，改为请求系统打开目标应用。
    private var isRelayed = false
    /// 从另一个窗口静默移来、还隐藏着的应用。第一次用到时再显示并合组，退出时也要恢复。
    private var arrivals: Set<String> = []
    /// 从另一个窗口移来、还没有和这里的底板合过组的应用。系统仍把它们记在原来的分组里。
    private var inherited: Set<String> = []
    /// 用户从侧栏退出、还没有结束的应用。结束后图标和窗口都留着。
    private var quitting: Set<String> = []
    /// 系统正在关机或注销，应用依次退出不算用户关闭。
    private var isPoweringOff = false

    /// 进程仍在运行时，先定位主窗口。只有发出开窗请求后才进入等待。
    private enum PendingWindow {
        case locating(String, dropped: AXRef?)
        /// `source` 是请求时的前台，`catches` 是还能替它接住几次焦点。
        case opening(String, until: Date, source: pid_t?, catches: Int)

        var id: String {
            switch self {
            case .locating(let id, _), .opening(let id, _, _, _): return id
            }
        }
    }

    private var pendingWindow: PendingWindow?
    /// 刚由侧栏启动、还没有合组的应用。
    private var launchedID: String?
    private var isSwitching: Bool { requestedID != nil || pendingWindow != nil }
    private var scanTimer: Timer?
    private var visibilityTimer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var inputMonitor: Any?
    private lazy var mouseMonitor = WindowMouseMonitor(controller: self)
    private var restoreFrame: CGRect?

    init(settings: AppSettings, entry: WindowEntry) {
        self.settings = settings
        sharedWindowSize = entry.sharedWindowSize
        name = entry.name
        apps = entry.hostedApps.map { HostedApp(entry: $0, name: Self.displayName($0.path)) }
    }

    // MARK: - 状态

    func icon(for app: HostedApp) -> NSImage {
        NSWorkspace.shared.icon(forFile: app.entry.path)
    }

    static func displayName(_ path: String) -> String {
        let name = FileManager.default.displayName(atPath: path)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    /// 给这个窗口起名，留空时恢复按应用称呼。
    func rename(_ name: String) {
        self.name = name
        save()
    }

    // MARK: - 生命周期

    func start(waiting: Bool = false, relayed: Bool = false, hidden: [String] = [], parked: Bool = false) {
        isWaiting = waiting
        isRelayed = relayed
        arrivals = Set(hidden)
        inherited = arrivals
        let center = NSWorkspace.shared.notificationCenter
        let handlers: [(Notification.Name, @MainActor (StitchController, pid_t) -> Void)] = [
            (NSWorkspace.didActivateApplicationNotification, { $0.applicationActivated($1) }),
            (NSWorkspace.didHideApplicationNotification, { $0.applicationHidden($1) }),
            (NSWorkspace.didUnhideApplicationNotification, { controller, _ in controller.scan() }),
            (NSWorkspace.didLaunchApplicationNotification, { controller, _ in controller.scan() }),
            (NSWorkspace.didTerminateApplicationNotification, { controller, _ in controller.scan() }),
            (NSWorkspace.willPowerOffNotification, { controller, _ in controller.isPoweringOff = true })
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
        if parked, stageEnabled, parkingFrame != nil {
            setMode(.parked)
        } else if waiting {
            setMode(.hidden)
        } else {
            // 正在使用的应用就在这个窗口里时直接贴上去，中间不显示欢迎页。
            setMode(isTrusted && frontmostApp != nil ? .hidden : .standalone)
        }
        // 一开始就是欢迎页时模式没有变化，监听要在这里启动。
        updateMouseMonitor()
        scan()
    }

    /// 退出前显示所有由本应用隐藏的应用。`handingOver` 时让它们保持隐藏，返回给接替的窗口。
    @discardableResult
    func shutdown(handingOver: Bool = false) -> [String] {
        let hidden = handingOver ? Array(arrivals.union(hiddenByUs.values.map(\.bundleID))) : []
        if handingOver {
            hiddenByUs.removeAll()
            arrivals.removeAll()
        }
        requestedID = nil
        rememberCurrentSize()
        // 使切换后排队的可见性检查失效，避免退出时把刚恢复的窗口再次隐藏。
        activeID = nil
        pendingWindow = nil
        grouped.removeAll()
        scanTimer?.invalidate()
        visibilityTimer?.invalidate()
        closeTimer?.invalidate()
        observers.forEach(NSWorkspace.shared.notificationCenter.removeObserver)
        observers.removeAll()
        if let inputMonitor { NSEvent.removeMonitor(inputMonitor) }
        inputMonitor = nil
        mouseMonitor.stop()
        stopFollowing()
        stageTask?.cancel()
        hiddenByUs.keys.forEach { NSRunningApplication(processIdentifier: $0)?.unhide() }
        hiddenByUs.removeAll()
        arrivals.forEach(reveal)
        // 系统回调持有监听的地址，对象释放前要先取消登记。
        watcher.watch([])
        save()
        return hidden
    }

    /// 恢复显示一个静默移来的应用。
    private func reveal(_ id: String) {
        guard arrivals.remove(id) != nil else { return }
        NSRunningApplication.runningApplications(withBundleIdentifier: id).forEach { $0.unhide() }
    }

    /// 正在前台、可以直接显示的应用。
    private var frontmostApp: HostedApp? {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        return apps.first { $0.id == front && (!didInitialScan || canShow($0)) }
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
        let before = snapshots
        snapshots = Dictionary(uniqueKeysWithValues: found.map { ($0.bundleID, reconciled($0, before: before[$0.bundleID])) })
        if let chosen = chosenWindow, pendingWindow == nil || snapshots[chosen.id]?.window != nil { chosenWindow = nil }
        let listed = Set(snapshots.values.flatMap { $0.windows.compactMap(\.number) })
        stackedWindows.removeAll { !listed.contains($0) }
        updateKnownWindows()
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
            updateWindows(at: index)
        }
        let isFirst = !didInitialScan
        didInitialScan = true

        if let requestedID, snapshots[requestedID] == nil { self.requestedID = nil }
        if let activeID, snapshots[activeID] == nil {
            // 后台应用退出时保留用户当前的前台，避免自动切回其他已加入的应用。
            if quitting.contains(activeID), !isSwitching, CACurrentMediaTime() - activeFrontTime < 3 {
                showNext(after: activeID)
            } else if NSApp.isActive, !isSwitching {
                activateFallback()
            } else {
                self.activeID = nil
                hideHost()
            }
            // 刚才还在前台的应用退出了，也算用户关掉了它。
            if CACurrentMediaTime() - activeFrontTime < 3 { closeIfEmptied(activeID) }
        } else if let activeID, let window = snapshots[activeID]?.window,
                  NSWorkspace.shared.frontmostApplication?.processIdentifier == snapshots[activeID]?.pid,
                  previousWindow.map({ !CFEqual(window.ref.element, $0.ref.element) }) ?? true {
            // 原来的窗口已关闭，改为拼接同一应用的另一个窗口。
            alignWindow(window)
        }
        if let pendingWindow {
            // 添加前启动的扫描不包含新选择，等下一轮再决定是否开窗。
            if scanningID == pendingWindow.id { resumeSwitch(pendingWindow) }
        } else if isFirst, !isWaiting, let first = frontmostApp ?? apps.first(where: { !arrivals.contains($0.id) && canShow($0) }) ?? apps.first(where: canShow) {
            activate(first.id, relayed: isRelayed)
        } else {
            // 前台应用没有可以贴合的窗口，补上启动时没有显示的欢迎页。
            if isFirst, !isWaiting, mode == .hidden { setMode(.standalone) }
            reconcileActive()
        }
        if apps != previous || isFirst { delegate?.stitchDidChange() }
        if needsRescan {
            needsRescan = false
            scan()
        }
    }

    /// 扫描期间可能刚换过窗口。应用被隐藏时系统不再列出它的窗口，沿用隐藏前的列表。
    private func reconciled(_ found: AppSnapshot, before: AppSnapshot?) -> AppSnapshot {
        var found = found
        if hiddenByUs[found.pid] != nil, let before, before.pid == found.pid, before.windows.count > found.windows.count {
            found.windows = before.windows
        }
        if let chosen = chosenWindow, chosen.id == found.bundleID { return found.choosing(chosen.number) ?? found }
        // 当前窗口关闭后，系统可能把浮着的预览当成主窗口，优先回到上一扇用过的。
        if let before, before.pid == found.pid, let old = before.window?.number, found.window?.number != old {
            // 用户刚把这扇窗口拖进来，以它为准。
            if case .locating(found.bundleID, _?) = pendingWindow { return found }
            let open = found.windows.filter { !$0.isMinimized }.compactMap(\.number)
            // 隐藏时系统可能只列出应用的主窗口，用户离开时的那扇还在就不换。
            if let last = open.contains(old) ? old : stackedWindows.last(where: open.contains) { return found.choosing(last) ?? found }
        }
        return found
    }

    private func updateWindows(at index: Int) {
        let snapshot = snapshots[apps[index].id]
        let windows = snapshot?.windows ?? []
        // 只有一扇时不需要区分，也不读标题。
        apps[index].windows = windows.count < 2 ? [] : windows.compactMap { window in
            window.number.map { HostedWindow(id: $0, title: window.title) }
        }
        apps[index].currentWindow = snapshot?.window?.number
    }

    // MARK: - 新开的窗口

    private func updateKnownWindows() {
        watcher.watch(Set(snapshots.values.map(\.pid)))
        knownWindows = knownWindows.filter { pid, _ in snapshots.values.contains { $0.pid == pid } }
        for snapshot in snapshots.values {
            let numbers = Set(snapshot.windows.compactMap(\.number)).subtracting(arriving)
            guard snapshot.bundleID == activeID, mode == .stitched, hiddenByUs[snapshot.pid] == nil else {
                // 隐藏期间读不到显示状态，只增不减，避免切回来时把原有的窗口当成新开的。
                knownWindows[snapshot.pid, default: []].formUnion(numbers)
                continue
            }
            let shown = Set(StageGrouper.onScreen(numbers).keys)
            // 有的应用关窗时只是藏起来，下次再显示仍算新开。当前窗口也看不到时说明切到了别处，保留原有记录。
            if snapshot.window?.number.map(shown.contains) == true { knownWindows[snapshot.pid] = shown }
            else { knownWindows[snapshot.pid, default: []].formUnion(numbers) }
        }
    }

    /// 当前应用新开了普通窗口，直接贴合到内容区并成为当前窗口。
    private func windowAppeared(_ ref: AXRef, of pid: pid_t, event: WindowWatcher.Event) {
        guard let snapshot = snapshots.values.first(where: { $0.pid == pid }), knownWindows[pid] != nil else { return }
        AXUIElementSetMessagingTimeout(ref.element, AX.timeout)
        Task { @MainActor in
            guard let number = await windowID(of: ref),
                  number != snapshots[snapshot.bundleID]?.window?.number, !arriving.contains(number),
                  !keepsLanding(over: number, of: snapshot.bundleID),
                  event == .created || knownWindows[pid]?.contains(number) != true else { return }
            arriving.insert(number)
            defer { arriving.remove(number) }
            guard let (window, frame) = await prepare(ref, number: number, id: snapshot.bundleID, pid: pid) else { return }
            adopt(window, frame: frame, id: snapshot.bundleID, pid: pid)
        }
    }

    /// 切换到应用后，它自己提起了另一扇原有的窗口，把用户离开时的那扇放回最前。用户在这期间换的窗口不干预。
    private func keepsLanding(over number: Int, of id: String) -> Bool {
        guard let landed, activeID == id, !isSwitching, let snapshot = snapshots[id], let window = snapshot.window,
              window.number == landed.number, snapshot.windows.contains(where: { $0.number == number }) else { return false }
        let elapsed = ProcessInfo.processInfo.systemUptime - landed.time
        let inputs: [CGEventType] = [.keyDown, .leftMouseDown]
        guard elapsed < 1.5, inputs.allSatisfy({ CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: $0) > elapsed }) else { return false }
        actionQueue.async { AX.raise(window.ref.element) }
        return true
    }

    /// 刚创建的窗口可能还没有系统编号，稍等再取。
    private func windowID(of ref: AXRef) async -> Int? {
        for _ in 0..<15 {
            if let number = await Task.detached(priority: .userInitiated, operation: { AX.windowID(ref.element) }).value { return number }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return nil
    }

    /// 窗口可能先创建后显示，尺寸和按钮也会晚一点就绪。显示前就摆好，减少先浮出来再跳过去。
    private func prepare(_ ref: AXRef, number: Int, id: String, pid: pid_t) async -> (AppWindow, CGRect)? {
        for _ in 0..<60 {
            // 拖出标签页等操作还按着鼠标，松手后再收。
            if canAdopt(id: id, pid: pid), NSEvent.pressedMouseButtons == 0, let target = contentFrame {
                let expected = expectedSize(of: number, in: target.size), isKnown = isKnown(number, in: target.size)
                let found = await Task.detached(priority: .userInitiated) { () -> (AppWindow, AX.Placement)? in
                    guard let window = AppScanner.adoptable(ref.element) else { return nil }
                    // 有的窗口限制了尺寸，按它实际接受的大小判断是否就位。
                    return AX.place(ref.element, in: target, expecting: expected, isKnown: isKnown).map { (window, $0) }
                }.value
                if let found { remember(found.1, of: number, in: target.size) }
                if let (window, frame) = found.map({ ($0.0, $0.1.frame) }), StageGrouper.onScreen([number])[number]?.isClose(to: frame, within: 4) == true {
                    return (window, frame)
                }
            }
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
        return nil
    }

    private func canAdopt(id: String, pid: pid_t) -> Bool {
        mode == .stitched && activeID == id && followedID == id && !isSwitching && !isGrouping && !isPuttingAway
            && NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
    }

    private func adopt(_ window: AppWindow, frame: CGRect, id: String, pid: pid_t) {
        guard canAdopt(id: id, pid: pid), let number = window.number, var snapshot = snapshots[id], snapshot.pid == pid,
              snapshot.window?.number != number else { return }
        snapshot.windows.removeAll { $0.number == number }
        snapshot.windows.append(window)
        snapshots[id] = snapshot
        knownWindows[pid, default: []].insert(number)
        holding = (window.ref, frame, ProcessInfo.processInfo.systemUptime + 1)
        activate(id, window: number)
        // 补上原来那扇的标题。
        scan()
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.1) { [weak self] in self?.releaseHeldWindow(number) }
    }

    /// 应用坚持使用自己的大小时，底板改为贴合它，但不保存成共享尺寸。
    private func releaseHeldWindow(_ number: Int) {
        guard let held = holding, ProcessInfo.processInfo.systemUptime >= held.until else { return }
        holding = nil
        guard mode == .stitched, !isSwitching, !isGrouping, let activeID, snapshots[activeID]?.window?.number == number,
              let clientFrame, let contentFrame, let frame = AX.frame(held.window.element) else { return }
        guard boxArea != nil || !frame.isClose(to: clientFrame, within: 1) else { return }
        let expected = expectedSize(of: number, in: contentFrame.size)
        actionQueue.async { [weak self] in
            // 刚显示时的限制可能是暂时的，再请求一次。
            guard let placed = AX.place(held.window.element, in: contentFrame, expecting: expected) else { return }
            DispatchQueue.main.async {
                guard let self else { return }
                self.settle(placed, of: number, in: contentFrame)
                guard placed.boxed == nil, !self.isSwitching, !self.isGrouping, self.snapshots[activeID]?.window?.number == number,
                      !placed.frame.isClose(to: contentFrame, within: 1) else { return }
                self.stopFollowing()
                self.orderHost()
            }
        }
    }

    // MARK: - 放不满内容区的窗口

    private func remember(_ placed: AX.Placement, of number: Int?, in area: CGSize) {
        guard let number else { return }
        boxes[number] = placed.boxed.map { Box(area: area, size: $0, isKnown: true) }
    }

    /// 这扇窗口在这么大的内容区里会采用的大小，为空表示能占满。
    private func expectedSize(of number: Int?, in area: CGSize) -> CGSize? {
        guard let box = number.flatMap({ boxes[$0] }) else { return nil }
        return box.area == area ? box.size : Letterbox.scaled(box.size, toFit: area)
    }

    private func isKnown(_ number: Int?, in area: CGSize) -> Bool {
        number.flatMap { boxes[$0] }.map { $0.isKnown && $0.area == area } ?? false
    }

    private func placement(of number: Int?, in area: CGRect) -> CGRect {
        expectedSize(of: number, in: area.size).map { Letterbox.centered($0, in: area) } ?? area
    }

    /// 窗口停在 `frame` 时内容区的位置，占满时为空。
    private func boxArea(around frame: CGRect, of number: Int?) -> CGRect? {
        guard let box = number.flatMap({ boxes[$0] }), abs(box.size.width - frame.width) <= 1, abs(box.size.height - frame.height) <= 1 else { return nil }
        return Letterbox.area(box.area, around: frame)
    }

    /// 记下窗口实际的位置。它仍是当前窗口时，底板随之更新。
    private func settle(_ placed: AX.Placement, of number: Int?, in area: CGRect) {
        remember(placed, of: number, in: area.size)
        guard mode == .stitched, requestedID == nil, followedID == activeID, !isDraggingHost,
              let activeID, let number, snapshots[activeID]?.window?.number == number,
              placed.boxed != nil || boxArea != nil else { return }
        boxArea = placed.boxed == nil ? nil : area
        clientFrame = placed.frame
        sharedOrigin = contentFrame?.origin
        applyHost()
        if let contentFrame { alignStack(to: contentFrame, resizing: true) }
    }

    /// 没有占满的窗口改变大小后，重新按比例放大并居中。返回是否需要调整。
    private func refitBox(from frame: CGRect) -> Bool {
        guard let area = boxArea, let activeID, let window = snapshots[activeID]?.window else { return false }
        isResizingBox = false
        let target = fitted(area)
        if target == area, isKnown(window.number, in: target.size), placement(of: window.number, in: target).isClose(to: frame, within: 1) {
            lastRefit = nil
            return false
        }
        guard lastRefit != frame else { return false }
        lastRefit = frame
        let expected = expectedSize(of: window.number, in: target.size).flatMap { Letterbox.hasSameRatio($0, frame.size) ? $0 : nil }
        actionQueue.async { [weak self] in
            guard let placed = AX.place(window.ref.element, in: target, expecting: expected) else { return }
            DispatchQueue.main.async {
                self?.settle(placed, of: window.number, in: target)
                self?.rememberCurrentSize()
            }
        }
        follow.boost()
        return true
    }

    /// 刚收进来的窗口自己改了大小时改回去。用户按着鼠标调整时不干预。
    private func holdsFrame(_ frame: CGRect) -> Bool {
        guard let held = holding, ProcessInfo.processInfo.systemUptime < held.until, let activeID,
              let current = snapshots[activeID]?.window, CFEqual(current.ref.element, held.window.element) else { return false }
        guard NSEvent.pressedMouseButtons == 0 else {
            holding = nil
            return false
        }
        guard !frame.isClose(to: held.frame, within: 1) else { return false }
        actionQueue.async { AX.setFrame(held.frame, of: held.window.element) }
        return true
    }

    private func activateFallback() {
        activeID = nil
        clientFrame = nil
        stopFollowing()
        // 移除当前项期间，用户新选的应用优先于侧栏第一项。
        if removingID != nil, deferredActivation != nil { return }
        if let next = apps.first(where: canShow) {
            activate(next.id)
        } else {
            setMode(.standalone)
        }
    }

    /// 应用被隐藏时读不到窗口，但仍可以切换过去。
    private func canShow(_ app: HostedApp) -> Bool {
        if arrivals.contains(app.id) { return true }
        guard let snapshot = snapshots[app.id] else { return false }
        return snapshot.window != nil || hiddenByUs[snapshot.pid] != nil
    }

    /// 应用自行显示、最小化或进入全屏后，让底板状态与之一致。
    private func reconcileActive() {
        // 拖动时避免在主线程等待目标应用响应可见性查询。
        guard !isGrouping, !isPuttingAway, !isDraggingWindow else { return }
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
            if mode == .stitched { hideHost() }
            return
        }
        if visibilityChecks == 0 { checkVisibility(delays: [0]) }
    }

    private func scheduleWindowScan() {
        // 复用周期扫描，避免多条激活通知分别启动轮询。
        var delay: TimeInterval = 0.3
        // 新窗口出现后要尽快接上，否则会在缩略图里停留。
        if case .opening = pendingWindow { delay = 0.1 }
        scanTimer?.fireDate = Date(timeIntervalSinceNow: delay)
    }

    // MARK: - 关闭当前窗口

    /// 关闭窗口没有统一的通知，有的应用只是把窗口藏起来。直接看窗口还在不在屏幕上。
    private func watchActiveWindow(_ enabled: Bool) {
        closeTimer?.invalidate()
        closeTimer = nil
        shownWindow = nil
        missingCount = 0
        guard enabled else { return }
        let timer = Timer(timeInterval: 0.08, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkActiveWindow() }
        }
        RunLoop.main.add(timer, forMode: .common)
        closeTimer = timer
    }

    private func checkActiveWindow() {
        guard mode == .stitched, !isSwitching, !isGrouping, !isPuttingAway, let activeID, followedID == activeID,
              let snapshot = snapshots[activeID], let number = snapshot.window?.number, let host = delegate?.stitchPanel else { return }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == snapshot.pid { activeFrontTime = CACurrentMediaTime() }
        let visible = StageGrouper.onScreen([number, host.windowNumber])
        // 切到其他桌面空间、收进缩略图或打开调度中心时，底板也会消失或缩小，都不是关闭。
        guard let place = visible[host.windowNumber], place.isClose(to: Screens.toAX(host.frame), within: 4) else {
            missingCount = 0
            return
        }
        if visible[number] != nil {
            shownWindow = number
            closingWindow = nil
            missingCount = 0
        } else if shownWindow == number {
            missingCount += 1
            if missingCount == 2 { _ = closeActiveWindow() }
        }
    }

    /// 应用的关闭按钮代表整个窗口：StitchWindow 留在原地，换成侧栏里的下一个应用。
    /// 不是用户在这里关闭的返回否，按原来的方式收起底板。
    private func closeActiveWindow() -> Bool {
        guard mode == .stitched, let id = activeID, let old = snapshots[id], let window = old.window, let number = window.number,
              shownWindow == number, CACurrentMediaTime() - activeFrontTime < 0.8,
              NSRunningApplication(processIdentifier: old.pid)?.isHidden != true,
              StageGrouper.onScreen([number])[number] == nil else { return false }
        shownWindow = nil
        closingWindow = number
        scanQueue.async { [weak self] in
            let isElsewhere = AX.bool(window.ref.element, kAXMinimizedAttribute) || AX.bool(window.ref.element, "AXFullScreen")
            let other = AppScanner.snapshots(of: [AppScanner.Target(bundleID: id, pid: old.pid, current: nil)]).first?.window
            DispatchQueue.main.async {
                guard let self, self.activeID == id, self.mode == .stitched, !self.isSwitching, !self.isGrouping else { return }
                // 同一应用还有别的窗口时继续用它，由扫描接管。
                guard !isElsewhere, other == nil || other?.number == number || other?.isMinimized == true else { return self.scan() }
                guard self.quitting.contains(id) else { return self.showNext(after: id) }
                // 退出时窗口比进程先消失，现在切换会被系统随后选中的应用打断。进程结束后由扫描接着处理。
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                    guard let self, self.activeID == id, !self.isSwitching, !self.isGrouping,
                          NSRunningApplication(processIdentifier: old.pid)?.isTerminated == false else { return }
                    self.showNext(after: id)
                }
            }
        }
        return true
    }

    private func showNext(after id: String) {
        if let old = snapshots[id] {
            snapshots[id] = AppSnapshot(bundleID: id, pid: old.pid, window: nil)
            if let index = apps.firstIndex(where: { $0.id == id }) { updateWindows(at: index) }
            grouped.removeValue(forKey: old.pid)
        }
        stopFollowing()
        activeID = nil
        // 应用已经退出时，系统会换到别的分组。先由底板接回前台，再切换。
        if quitting.contains(id), !NSApp.isActive, snapshots[id] == nil {
            NSApp.activate(ignoringOtherApps: true)
            Task { @MainActor in
                for _ in 0..<20 where !NSApp.isActive { try? await Task.sleep(nanoseconds: 16_000_000) }
                guard activeID == nil, !isSwitching, !isGrouping else { return }
                showFollowing(id)
                // 底板取得前台的时间不固定，可能晚于切换，这时再交还一次。
                try? await Task.sleep(nanoseconds: 500_000_000)
                if NSApp.isActive { returnFocus() }
            }
            return
        }
        showFollowing(id)
    }

    private func showFollowing(_ id: String) {
        // 从它的下一个开始找，到底后从头继续，跳过没有打开窗口的。
        let start = (apps.firstIndex { $0.id == id } ?? -1) + 1
        if let next = (apps[start...] + apps[..<start]).first(where: { $0.id != id && canShow($0) }) {
            activate(next.id)
        } else {
            clientFrame = nil
            // 前台停在没有窗口的应用上时，台前调度会把欢迎页也收走。
            NSApp.activate(ignoringOtherApps: true)
            setMode(.standalone)
            closeIfEmptied(id)
        }
        delegate?.stitchDidChange()
    }

    /// 唯一的应用被关掉后，由主进程决定要不要关闭这个窗口。侧栏里还有其他应用时保留分组。
    private func closeIfEmptied(_ id: String) {
        // 从侧栏退出的应用还要留着图标，等用户再次启动。
        guard apps.map(\.id) == [id], !quitting.contains(id) else { return }
        // 稍等片刻，应用可能马上又打开窗口，关机时也会先关掉窗口。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self, !self.isPoweringOff, self.apps.map(\.id) == [id], self.mode != .stitched,
                  !self.isSwitching, !self.isGrouping, self.snapshots[id]?.window == nil else { return }
            self.delegate?.stitchDidEmpty()
        }
    }

    // MARK: - 切换

    private func resumeSwitch(_ pending: PendingWindow) {
        if case .opening(let id, let deadline, _, _) = pending, snapshots[id]?.window == nil {
            if Date() < deadline { return scheduleWindowScan() }
            pendingWindow = nil
            delegate?.stitchShowNotice("没有等到窗口，请确认应用已打开一个窗口")
            reconcileActive()
            return
        }
        // 首次扫描为空时也交给切换流程，由它决定复用隐藏窗口还是请求重开。
        pendingWindow = nil
        activate(pending.id, relayed: isRelayed)
        launchedID = nil
    }

    /// 切换到侧栏中第 `position` 个应用（从 0 开始），没有那么多应用时不做任何事。
    func press(position: Int, relayed: Bool) {
        guard apps.indices.contains(position) else { return }
        press(apps[position].id, relayed: relayed)
    }

    /// 点击图标或按下快捷键。应用已经在前台时，轮换到它的下一扇窗口。
    func press(_ id: String) { press(id, relayed: false) }

    private func press(_ id: String, relayed: Bool) {
        let now = ProcessInfo.processInfo.systemUptime
        // 双击图标时第二下不算轮换，否则切过去就换了窗口。
        let isRepeat = lastSelection.id == id && now - lastSelection.time < NSEvent.doubleClickInterval
        if mode == .stitched, activeID == id, followedID == id, !isSwitching, !isGrouping, let snapshot = snapshots[id],
           NSWorkspace.shared.frontmostApplication?.processIdentifier == snapshot.pid,
           let next = apps.first(where: { $0.id == id })?.nextWindow {
            if !isRepeat { activate(id, window: next) }
            return
        }
        lastSelection = (id, now)
        activate(id, relayed: relayed)
    }

    /// 沿侧栏切换到上一个或下一个应用，或它的下一扇窗口。
    func cycle(forward: Bool, throughWindows: Bool, relayed: Bool) {
        var current: CycleStop?
        if isGrouping || isSwitching {
            current = heading ?? activeID.map { CycleStop(app: $0) }
        } else if let active = apps.first(where: { $0.id == activeID }), canShow(active) {
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            // 从别处切来时先回到上次使用的应用。
            guard front == active.pid || (front == getpid() && mode == .stitched) else { return activate(active.id, relayed: relayed) }
            current = CycleStop(app: active.id)
        }
        guard let next = apps.stop(after: current ?? CycleStop(app: ""), forward: forward, throughWindows: throughWindows, canShow: canShow) else { return }
        if let window = next.window { activate(next.app, window: window, relayed: relayed) } else { activate(next.app, relayed: relayed) }
    }

    /// 切换到应用的指定窗口。先把它摆到共享位置，再提到最前，和切换应用走同一流程。
    func activate(_ id: String, window number: Int) { activate(id, window: number, relayed: false) }

    private func activate(_ id: String, window number: Int, relayed: Bool) {
        guard !isGrouping, pendingWindow == nil, let index = apps.firstIndex(where: { $0.id == id }),
              let snapshot = snapshots[id], let next = snapshot.choosing(number) else {
            activate(id, relayed: relayed)
            // 合组期间先记下要去的窗口，结束后再换。
            if isGrouping, deferredActivation?.app == id { deferredActivation = CycleStop(app: id, window: number) }
            heading = CycleStop(app: id, window: number)
            return
        }
        if snapshot.window?.number != number {
            // 换下的窗口留在原处，先记住用户调整过的尺寸。
            rememberCurrentSize()
            if activeID == id, mode == .stitched, let old = snapshot.window?.number { markUsed(old) }
            chosenWindow = (id, number)
            snapshots[id] = next
            if let hidden = hiddenByUs[snapshot.pid] { hiddenByUs[snapshot.pid] = hidden.choosing(number) ?? hidden }
            updateWindows(at: index)
        }
        activate(id, relayed: relayed)
        delegate?.stitchDidChange()
    }

    /// 应用内用 ⌘` 等方式换到了另一扇叠放的窗口，跟着换过去。
    private func adoptWindow(_ number: Int, of snapshot: AppSnapshot) -> Bool {
        guard snapshot.window?.number != number, stackedWindows.contains(number), !isSwitching,
              ProcessInfo.processInfo.systemUptime - lastRaise > 0.6,
              NSWorkspace.shared.frontmostApplication?.processIdentifier == snapshot.pid else { return false }
        activate(snapshot.bundleID, window: number)
        return true
    }

    private func markUsed(_ number: Int) {
        stackedWindows.removeAll { $0 == number }
        stackedWindows.append(number)
    }

    /// 让叠在后面的窗口跟上当前窗口。
    private func alignStack(to frame: CGRect, resizing: Bool) {
        guard !stackedWindows.isEmpty, let activeID, let snapshot = snapshots[activeID] else { return }
        let windows = snapshot.windows.filter {
            $0.number.map(stackedWindows.contains) == true && $0.number != snapshot.window?.number && !$0.isMinimized
        }.map(\.ref)
        guard !windows.isEmpty, stackFrame.offer(StackMove(windows: windows, frame: frame, resizing: resizing)) else { return }
        stackQueue.async { [stackFrame] in
            guard let move = stackFrame.take() else { return }
            for window in move.windows {
                if move.resizing { AX.setFrame(move.frame, of: window.element) }
                else { AX.setPosition(move.frame.origin, of: window.element) }
            }
        }
    }

    func activate(_ id: String) { activate(id, relayed: false) }

    private func resume(_ stop: CycleStop) {
        if let window = stop.window { activate(stop.app, window: window) } else { activate(stop.app) }
    }

    /// `relayed` 表示请求来自另一个进程，例如菜单栏和快捷键。
    private func activate(_ id: String, relayed: Bool) {
        isRelayed = relayed
        isWaiting = false
        heading = CycleStop(app: id, window: snapshots[id]?.window?.number)
        delegate?.stitchDidFocus()
        // 重复点击立即检查新窗口，沿用已经发出的开窗请求。
        if pendingWindow?.id == id { return scan() }
        // 自动合组期间只保留最后一次选择，结束后由扫描接续切换。
        if isGrouping {
            guard id != removingID, apps.contains(where: { $0.id == id }) else { return }
            deferredActivation = CycleStop(app: id)
            return
        }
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
        if arrivals.contains(id), snapshot != nil, snapshot?.window == nil { return locateArrival(id) }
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
        // 关闭台前调度时，后面的切换流程会恢复显示。
        if arrivals.contains(id), !stageEnabled { arrivals.remove(id) }
        if arrivals.contains(id) { return locateArrival(id) }
        requestedID = id
        let source = NSWorkspace.shared.frontmostApplication?.processIdentifier
        let target = sharedFrame(for: window)
        let expected = expectedSize(of: window.number, in: target.size), isKnown = isKnown(window.number, in: target.size)
        let ref = window.ref
        // 隐藏时先摆好窗口，跨进程操作结束后再确认用户仍停留在本次切换。
        actionQueue.async { [weak self] in
            let placed = snapshot.window.flatMap { AX.place($0.ref.element, in: target, expecting: expected, isKnown: isKnown) }
            if placed != nil {
                if window.isMinimized { AX.setBool(false, kAXMinimizedAttribute, of: ref.element) }
            } else if let original = hidden?.windowWhileHidden(), app.isHidden,
                      let bounds = AX.frame(original) {
                let goal = expected.map { Letterbox.centered($0, in: target) } ?? target
                // 这里只写入布局，窗口重新出现后仍按系统当前的窗口列表确认分组。
                if bounds != goal { AX.setFrame(goal, of: original) }
            }
            DispatchQueue.main.async {
                if let placed { self?.remember(placed, of: window.number, in: target.size) }
                guard let self, self.requestedID == id, !self.isGrouping else { return }
                let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
                if placed == nil, front == source || front == snapshot.pid {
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
                } else if front == source, self.stageEnabled || self.isRelayed {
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

    /// 有的应用隐藏时读不到窗口，先恢复显示，再和刚添加的应用走同一流程。
    private func locateArrival(_ id: String) {
        reveal(id)
        pendingWindow = .locating(id, dropped: nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self] in self?.scan() }
    }

    private func openWindow(for hosted: HostedApp, snapshot: AppSnapshot?) {
        let deadline = Date(timeIntervalSinceNow: snapshot == nil ? 20 : 6)
        let source = reopenSource(for: snapshot)
        launchedID = snapshot == nil ? hosted.id : nil
        // 刚启动的应用可能在启动时和显示窗口时各激活一次。
        pendingWindow = .opening(hosted.id, until: deadline, source: source, catches: snapshot == nil ? 3 : 1)
        let configuration = NSWorkspace.OpenConfiguration()
        // 提前激活会让台前调度收走整个分组。等扫描到窗口再合组、交接焦点。
        let hidden = snapshot.flatMap { hiddenByUs.removeValue(forKey: $0.pid) }
        configuration.activates = !stageEnabled && hidden == nil
        NSWorkspace.shared.openApplication(at: URL(fileURLWithPath: hosted.entry.path), configuration: configuration)
        scheduleWindowScan()
    }

    private func reopenSource(for target: AppSnapshot?) -> pid_t? {
        let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
        // 欢迎页上只有底板自己。
        if stageEnabled, mode == .standalone, target == nil, front == getpid() { return front }
        guard stageEnabled, mode == .stitched, target.map({ grouped[$0.pid] == nil }) ?? true,
              let activeID, let pid = snapshots[activeID]?.pid, pid != target?.pid,
              confirmedWindow(for: pid) != nil, front == pid || front == getpid()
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
        guard isTrusted, !isGrouping, !isWaiting, pendingWindow == nil,
              let front = NSWorkspace.shared.frontmostApplication, !front.isHidden,
              let id = front.bundleIdentifier, apps.contains(where: { $0.id == id && $0.pid == front.processIdentifier }),
              requestedID == id || (requestedID == nil && activeID != id),
              let window = snapshots[id]?.window else { return }
        let requested = requestedID == id
        // 独立分组的激活不能把底板带走，手动合组后由扫描确认同台再接管。
        if stageEnabled, !requested, grouped[front.processIdentifier] == nil { return }
        requestedID = nil
        heading = nil
        landed = requested ? window.number.map { ($0, ProcessInfo.processInfo.systemUptime) } : nil
        rememberCurrentSize()
        // 切换较慢时用户可能又按了一次，从到达时算起，仍不算轮换。
        if activeID != id { lastSelection = (id, ProcessInfo.processInfo.systemUptime) }
        activeID = id
        hiddenByUs.removeValue(forKey: front.processIdentifier)
        if !stageEnabled { hideOthers(than: id) }
        alignWindow(window, preparedFor: requested ? front : nil)
        delegate?.stitchDidChange()
    }

    private func sharedFrame(for window: AppWindow) -> CGRect {
        fitted(CGRect(
            origin: sharedOrigin ?? window.frame.origin,
            size: sharedWindowSize ?? window.frame.size
        ))
    }

    private func alignWindow(_ window: AppWindow, preparedFor app: NSRunningApplication? = nil) {
        let target = sharedFrame(for: window)
        if sharedWindowSize == nil { sharedWindowSize = target.size }
        sharedOrigin = target.origin
        let expected = expectedSize(of: window.number, in: target.size), isKnown = isKnown(window.number, in: target.size)
        clientFrame = placement(of: window.number, in: target)
        boxArea = expected == nil ? nil : target
        lastMove = 0
        lastRaise = ProcessInfo.processInfo.systemUptime
        stopFollowing()
        if mode == .stitched { applyHost() }
        actionQueue.async { [weak self] in
            // 主动切换已预排窗口，外部切换只同步尺寸和位置。
            if let app {
                if app.isActive { AX.raise(window.ref.element) }
            } else if let placed = AX.place(window.ref.element, in: target, expecting: expected, isKnown: isKnown) {
                DispatchQueue.main.async { self?.settle(placed, of: window.number, in: target) }
            }
        }
        orderHost()
    }

    /// 只恢复由 StitchWindow 主动隐藏的应用，保留用户自行隐藏的状态。
    private func hide(_ pids: [pid_t]) {
        for pid in pids {
            guard let app = NSRunningApplication(processIdentifier: pid), !app.isHidden,
                  let id = app.bundleIdentifier, let snapshot = snapshots[id], snapshot.pid == pid else { continue }
            // hide() 的返回值不可靠，隐藏成功时也可能是 false，因此先登记，保证退出时能恢复。
            hiddenByUs[pid] = snapshot
            app.hide()
        }
    }

    /// 关闭台前调度时，切换后隐藏侧栏里的其他应用。
    private func hideOthers(than id: String) {
        let others = apps.filter { $0.id != id }.compactMap(\.pid)
        guard isRelayed else { return hide(others) }
        // 请求来自快捷键时，目标直接接管前台。上一个应用可能还没处理完失去焦点，这时隐藏它，系统会另选一个应用到前台。
        // 它正被目标和底板盖住，晚一点隐藏看不出来。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
            guard let self, !self.stageEnabled, self.activeID == id, !self.isSwitching else { return }
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            self.hide(others.filter { $0 != front })
        }
    }

    private func hideOtherMembers(except pid: pid_t) {
        // 合组时系统会重新显示窗口，交给 hide 按当前的 isHidden 判断。
        hide(grouped.keys.filter { $0 != pid })
    }

    private func attachHost(to window: AppWindow, frame: CGRect) {
        clientFrame = frame
        boxArea = boxArea(around: frame, of: window.number)
        isResizingBox = false
        lastRefit = nil
        let content = contentFrame ?? frame
        minimizedPID = nil
        setMode(.stitched)
        followedID = activeID
        knownSize = content.size
        if let number = window.number { markUsed(number) }
        follow.start(window.ref)
        alignStack(to: content, resizing: true)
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
            guard !self.isGrouping, !self.isSwitching, !self.isPuttingAway, self.activeID == id,
                  let snapshot = self.snapshots[id], let window = snapshot.window else { return }
            // 移动过程中两个接口读到的位置不同步，等停下来再判断。
            if self.isDraggingWindow || ProcessInfo.processInfo.systemUptime - self.lastMove < 0.5 {
                self.checkVisibility(delays: [0.3])
                return
            }
            guard let frame = AX.frame(window.ref.element), let host = self.delegate?.stitchPanel else { return }
            let shown = StageGrouper.presentation(pid: snapshot.pid, number: window.number, frame: frame, host: host,
                                                  area: self.boxArea(around: frame, of: window.number) ?? frame, stack: Set(self.stackedWindows))
            let front = NSWorkspace.shared.frontmostApplication?.processIdentifier
            if self.minimizeIfNeeded(snapshot, shown: shown, host: host, front: front) { return }
            if self.restoreStageIfNeeded(snapshot, shown: shown, host: host, front: front) { return }
            if let number = shown.client {
                if let top = shown.top, self.adoptWindow(top, of: snapshot) { return }
                if self.mode != .stitched || self.followedID != id { self.attachHost(to: window, frame: frame) }
                self.follow.setWindowNumber(number)
                self.delegate?.stitchOrderHost(below: number)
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
        if apps.contains(where: { $0.pid == pid }) { delegate?.stitchDidFocus() }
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
        if case .opening(let id, let deadline, let source?, let catches) = pendingWindow, catches > 0,
           snapshots[id].map({ $0.pid == pid }) ?? (NSRunningApplication(processIdentifier: pid)?.bundleIdentifier == id),
           stageEnabled, mode == .stitched || mode == .standalone,
           let front = NSWorkspace.shared.frontmostApplication?.processIdentifier, front == pid || front == source || front == getpid() {
            // 微信可能先激活再开窗，很多应用启动时也会抢前台。由底板接住焦点，避免系统在合组前收走原组。
            pendingWindow = .opening(id, until: deadline, source: source, catches: catches - 1)
            NSApp.activate(ignoringOtherApps: true)
            scan()
            return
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
            // 启动时碰巧在前台的不算，等用户真正切过来，否则会和第一个窗口同时合组。
            if self.isWaiting {
                self.isWaiting = false
                self.pendingWindow = .locating(id, dropped: nil)
                self.scan()
            } else if self.arrivals.contains(id) {
                // 移来后第一次使用，从 Dock 打开也归到这个窗口。
                self.activate(id)
            } else if self.snapshots[id]?.window == nil { self.scan() }
            else if id == self.activeID, self.requestedID == nil {
                // 按住底板拖动时，定期检查会等到松手，先排好这一次。
                if !self.stageEnabled { self.reorderNow() }
                self.orderHost()
                self.finishForward()
            }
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
            watchActiveWindow(next == .stitched)
        }
        applyHost()
    }

    /// 缩略图里的底板与合组后同样大小、同样位置，点开时不会跳动。
    private var parkingFrame: CGRect? {
        guard let sharedOrigin, let sharedWindowSize else { return nil }
        return host(for: fitted(CGRect(origin: sharedOrigin, size: sharedWindowSize)))
    }

    private func applyHost(dragging: Bool = false) {
        let frame = mode == .stitched ? contentFrame.map(host(for:)) : mode == .parked ? parkingFrame : nil
        delegate?.stitchApplyHost(mode: mode, frame: frame, dragging: dragging)
    }

    /// 点击 Dock 图标或菜单栏「恢复窗口」。
    func showMain(relayed: Bool = false) {
        if let id = activeID ?? (apps.first(where: canShow) ?? apps.first)?.id {
            activate(id, relayed: relayed)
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

    /// 用户点了侧栏空白处或其中的按钮。底板被别的窗口盖住时，和当前应用一起来到最前。
    /// 不算切换应用，按住后可以接着拖动。台前调度自己管理整组的前后。
    func bringForward() { bringForward {} }

    /// 来到最前之后再执行 `next`，不需要时立即执行。菜单会在别的应用取得前台时收起，设置窗口也要取得前台，都不能和这里争抢。
    func bringForward(then next: @escaping () -> Void) {
        guard !stageEnabled, mode == .stitched, !isGrouping, !isSwitching, let activeID, let snapshot = snapshots[activeID],
              let window = snapshot.window?.ref, let app = NSRunningApplication(processIdentifier: snapshot.pid),
              NSWorkspace.shared.frontmostApplication?.processIdentifier != snapshot.pid else { return next() }
        afterForward = next
        // 应用有几扇窗口时，激活只会带出它最近用过的一扇。
        lastRaise = ProcessInfo.processInfo.systemUptime
        actionQueue.async { AX.raise(window.element) }
        _ = requestActivation(of: app)
        // 系统没有把前台交给应用时，点击仍要生效。
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.finishForward() }
    }

    private func finishForward() {
        let next = afterForward
        afterForward = nil
        next?()
    }

    /// 用户点了缩略图里的底板时，把里面的应用也带出来。
    func becameActive() {
        guard mode == .parked else { return reorder() }
        guard !isGrouping, !isSwitching else { return }
        showMain()
    }

    /// 从访达或 Dock 启动时，系统也会激活主进程。底板随后来到台前，才是用户点了缩略图。
    func becameActiveByUser() {
        guard mode == .parked else { return reorder() }
        Task { @MainActor in
            for _ in 0..<40 where mode == .parked {
                if let host = delegate?.stitchPanel, StageGrouper.isOnStage(host) { return becameActive() }
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
        }
    }

    /// 菜单弹出期间主线程只处理菜单事件，因此必须同步排好。
    func reorderNow() {
        guard !isPuttingAway, mode == .stitched, let activeID, let pid = snapshots[activeID]?.pid, let clientFrame,
              let host = delegate?.stitchPanel,
              let number = StageGrouper.presentation(pid: pid, number: snapshots[activeID]?.window?.number, frame: clientFrame, host: host).client else {
            return
        }
        delegate?.stitchOrderHost(below: number)
    }

    // MARK: - 台前调度分组

    private func confirmedWindow(for pid: pid_t) -> Int? {
        guard let number = grouped[pid], !unconfirmedWindows.contains(number) else { return nil }
        return number
    }

    /// 台前调度会把同一应用的窗口收进同一枚缩略图，合组和恢复时这些窗口都算自己人。
    private func groupScope() -> Set<Int> {
        Set(grouped.values).union(windowNumbers(of: Set(grouped.keys)))
    }

    private func windowNumbers(of pids: Set<pid_t>) -> Set<Int> {
        Set(snapshots.values.filter { pids.contains($0.pid) }.flatMap { $0.windows.compactMap(\.number) })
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
        // 关闭台前调度后没有缩略图，底板不能单独留在桌面上。
        if !enabled, mode == .parked { setMode(.hidden) }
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
        if isTrusted && (mode == .stitched || mode == .standalone) { mouseMonitor.start() }
        else { mouseMonitor.stop() }
    }

    var dropHost: NSPanel? {
        guard isTrusted, !isGrouping, !isSwitching, !isDraggingHost, mode != .hidden,
              let host = delegate?.stitchPanel, host.isVisible, NSApp.keyWindow == nil else { return nil }
        return host
    }

    var dropRail: RailView? { delegate?.stitchRail }
    var dropClientID: Int? {
        guard mode == .stitched, let activeID, let window = snapshots[activeID]?.window else { return nil }
        return AX.windowID(window.ref.element)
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
                    || (mode == .stitched && item.bundleID == activeID) || item.pid == minimizedPID else { continue }
            let current = item.window.flatMap { AX.windowID($0.ref.element) }
            guard (current ?? hiddenByUs[item.pid]?.window?.number) == number else { continue }
            next[item.pid] = number
        }
        grouped = next
        unconfirmedWindows.formIntersection(next.values)
        if let visible { inherited.subtract(snapshots.values.filter { visible[$0.pid] != nil }.map(\.bundleID)) }
        if let visible { unconfirmedWindows.subtract(visible.values) }
        return true
    }

    /// 指针是否在当前应用的最小化按钮上。底板没有自己的红绿灯，由应用的按钮代表整个窗口。
    func isMinimizeButton(at point: CGPoint, receiver: Int) -> Bool {
        guard stageEnabled, mode == .stitched, !isSwitching, !isGrouping, !isDraggingHost, !isPuttingAway,
              let activeID, let snapshot = snapshots[activeID], let window = snapshot.window, window.number == receiver,
              grouped[snapshot.pid] == receiver, let frame = clientFrame,
              // 先按位置排除，避免每次点击都查询应用。
              CGRect(x: frame.minX, y: frame.minY, width: 110, height: 60).contains(point),
              let button = window.minimizeButton?.element, let bounds = AX.frame(button) else { return false }
        return bounds.insetBy(dx: -2, dy: -2).contains(point)
    }

    /// 把底板和应用作为一组收进左侧缩略图，和系统收起一个分组完全一样。
    ///
    /// 直接最小化只会带走应用自己，这里改用台前调度的「显示桌面」。
    func putAway() {
        guard stageEnabled, mode == .stitched, !isPuttingAway, let activeID, let snapshot = snapshots[activeID] else { return }
        rememberCurrentSize()
        isPuttingAway = true
        wasTogether = false
        Task { @MainActor in
            // 应用若仍是前台，之后在 Dock 里点它不会有任何反应。先由底板接过前台。
            NSApp.activate(ignoringOtherApps: true)
            for _ in 0..<12 where !NSApp.isActive { try? await Task.sleep(nanoseconds: 16_000_000) }
            let isDone = StageGrouper.showDesktop()
            // 等系统收好再恢复层级检查，否则底板会被单独留在台前。
            try? await Task.sleep(nanoseconds: 600_000_000)
            isPuttingAway = false
            // 系统不支持时退回应用自己的最小化，底板随后跟着收起。
            if !isDone, let window = snapshot.window?.ref { AX.setBool(true, kAXMinimizedAttribute, of: window.element) }
        }
    }

    /// 台前调度下最小化没有任何通知，`AXMinimized` 也读不到，只能看到应用独自进了缩略图、底板留在台前。
    /// 从调度中心返回时也是这个样子，但那之前两者会先一起离开台前。
    private func minimizeIfNeeded(_ snapshot: AppSnapshot, shown: StageGrouper.Presentation,
                                  host: NSPanel, front: pid_t?) -> Bool {
        guard stageEnabled, mode == .stitched else {
            wasTogether = false
            return false
        }
        guard shown.host, shown.client == nil else {
            wasTogether = shown.host
            return false
        }
        guard wasTogether, front == getpid(),
              shown.isSplit(clientPID: snapshot.pid, hostID: host.windowNumber, front: front, grouped: grouped, own: windowNumbers(of: [snapshot.pid]), scope: groupScope()) else { return false }
        wasTogether = false
        minimizedPID = snapshot.pid
        hideHost()
        return true
    }

    /// 退出调度中心可能沿用原前台进程。按已合组的窗口编号恢复，保持后台成员隐藏。
    private func restoreStageIfNeeded(_ snapshot: AppSnapshot, shown: StageGrouper.Presentation,
                                      host: NSPanel, front: pid_t?) -> Bool {
        guard stageEnabled, mode == .stitched, host.isVisible,
              NSApp.keyWindow == nil, NSEvent.pressedMouseButtons == 0,
              let number = grouped[snapshot.pid],
              shown.isSplit(clientPID: snapshot.pid, hostID: host.windowNumber, front: front, grouped: grouped, own: windowNumbers(of: [snapshot.pid]), scope: groupScope()),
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
        // 静默移来的应用等用到时再显示。
        let ids = (groupExisting ? apps.map(\.id).filter { $0 != target && !arrivals.contains($0) } : []) + [target]
        groupExisting = false
        let members = ids.compactMap { id -> StageGrouper.Member? in
            guard let snapshot = snapshots[id], let window = snapshot.window, id == target || !window.isMinimized,
                  let app = NSRunningApplication(processIdentifier: snapshot.pid),
                  !AX.bool(window.ref.element, "AXFullScreen"),
                  let number = AX.windowID(window.ref.element), confirmedWindow(for: snapshot.pid) != number else { return nil }
            return StageGrouper.Member(app: app, window: window.ref.element, id: number)
        }
        guard !members.isEmpty else { return false }
        // 重启后应用还在台前、底板停在缩略图里时，应用留在原位，只把底板加进来。
        let isAnchored = mode == .parked && members.count == 1
            && StageGrouper.stagedApp(among: [members[0].app.processIdentifier]) != nil
        joinStage(members, target: target, host: host, restoring: false, anchored: isAnchored)
        return true
    }

    /// 只有原组中由本应用隐藏、且能被当前窗口完全遮住的单窗口成员可以参与恢复。
    private func hiddenMember(under current: StageGrouper.Member) async -> StageGrouper.Member? {
        let front = current.app
        guard front.isActive, let bounds = AX.frame(current.window) else { return nil }
        let frame = boxArea(around: bounds, of: current.id) ?? bounds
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
            let frame = placement(of: window.number, in: sharedFrame(for: window))
            if AX.frame(ref) != frame { AX.setFrame(frame, of: ref) }
            AX.setBool(false, kAXMinimizedAttribute, of: ref)
            // 微信隐藏时会重新创建辅助功能对象，后续合组和定位必须使用同一份引用。
            window.ref = AXRef(element: ref)
            snapshots[target] = AppSnapshot(bundleID: target, pid: pid, window: window, windows: snapshots[target]?.windows ?? [])
            // 还原窗口可能异步解除隐藏。提前 unhide 会让窗口先出现在台前再退回缩略图。
            for _ in 0..<20 {
                if !app.isHidden || Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: 16_000_000)
            }
            return StageGrouper.Member(app: app, window: ref, id: member.id)
        }
        return member
    }

    /// 跳过飞入动画，直接在原位显示目标。隐藏作用于整个应用，它有别的窗口时会打乱它们。
    private func landing(_ members: [StageGrouper.Member], target: String) -> StageGrouper.Landing? {
        guard let snapshot = snapshots[target], snapshot.windows.count == 1, let window = snapshot.window, window.isSingleStandardWindow,
              let member = members.first(where: { $0.id == window.number }) else { return nil }
        let frame = placement(of: window.number, in: sharedFrame(for: window))
        return StageGrouper.Landing(member: member) {
            if let ref = window.windowWhileHidden(), AX.frame(ref) != frame { AX.setFrame(frame, of: ref) }
        } shown: { [weak self] in
            // 微信等应用隐藏后会重新创建辅助功能对象，原来的引用不能再用。
            guard let self, self.snapshots[target]?.pid == snapshot.pid,
                  let element = AX.elements(AX.application(snapshot.pid), kAXWindowsAttribute).first(where: { AX.windowID($0) == member.id }) else { return }
            var fresh = window
            fresh.ref = AXRef(element: element)
            self.snapshots[target] = AppSnapshot(bundleID: target, pid: snapshot.pid, window: fresh, windows: [fresh])
        }
    }

    /// 当前应用，前提是它已经和底板成组。
    private func groupedMember() -> StageGrouper.Member? {
        guard let activeID, let snapshot = snapshots[activeID], let window = snapshot.window?.ref.element,
              let number = confirmedWindow(for: snapshot.pid), AX.windowID(window) == number,
              let app = NSRunningApplication(processIdentifier: snapshot.pid), !app.isHidden else { return nil }
        return StageGrouper.Member(app: app, window: window, id: number)
    }

    /// 静默移来的应用先在隐藏时摆好位置，再恢复显示。它会回到原来那组的缩略图里，随后由合组拉到这里。
    /// 返回是否已经摆好、没有最小化过。
    private func showArrival(_ member: StageGrouper.Member, id: String, host: NSPanel) async -> Bool {
        guard let window = snapshots[id]?.window else {
            reveal(id)
            return false
        }
        let frame = placement(of: window.number, in: sharedFrame(for: window))
        await Task.detached(priority: .userInitiated) {
            if AX.frame(window.ref.element) != frame { AX.setFrame(frame, of: window.ref.element) }
        }.value
        reveal(id)
        for _ in 0..<60 where member.app.isHidden { try? await Task.sleep(nanoseconds: 8_000_000) }
        await StageGrouper.present(host, with: member)
        let isSeparated = await StageGrouper.separate(member)
        // 隐藏时读到的窗口信息不完整，显示后重新读一次，后面才能判断能否在后台还原。
        let target = AppScanner.Target(bundleID: id, pid: member.app.processIdentifier, current: window.ref)
        let fresh = await Task.detached(priority: .userInitiated) { AppScanner.snapshots(of: [target]).first }.value
        if let fresh, fresh.window?.number == member.id { snapshots[id] = fresh }
        return !isSeparated && fresh?.window?.number == member.id && fresh?.window?.isMinimized == false
    }

    private func joinStage(_ members: [StageGrouper.Member], target: String, host: NSPanel, restoring: Bool, anchored: Bool = false) {
        let isLaunched = launchedID == target
        beginStageOperation()
        if mode == .hidden { setMode(.standalone) }
        if !restoring { stageParticipants.formUnion(grouped.keys) }
        stageParticipants.formUnion(members.map { $0.app.processIdentifier })
        stageTask = Task { @MainActor in
            let joiningPIDs = Set(members.map { $0.app.processIdentifier })
            let own = Set(members.map(\.id)).union(windowNumbers(of: joiningPIDs))
            let permitted = own.union(groupScope())
            let trusted = Set(members.filter { $0.app.bundleIdentifier.map(inherited.contains) == true }.map(\.id))
            var other: StageGrouper.Member?
            if restoring, let current = members.first { other = await hiddenMember(under: current) }
            var joining = members
            // 底板没有加进来时，仍按平时的顺序合组。
            var isJoined = false
            if anchored, let anchor = members.first { isJoined = await StageGrouper.pull(host, under: anchor) }
            // 另一个窗口在台前时，先让自己的分组回来，新成员才会加到这一组。
            if !restoring, !StageGrouper.isOnStage(host), let current = groupedMember(), !members.contains(where: { $0.id == current.id }) {
                await StageGrouper.bringForward(host, with: current)
            }
            if !restoring, !isJoined, let pid = snapshots[target]?.pid,
               let index = joining.firstIndex(where: { $0.app.processIdentifier == pid }) {
                await StageGrouper.present(host, with: joining[index])
                var isReady = isLaunched
                if arrivals.contains(target) {
                    isReady = await showArrival(joining[index], id: target, host: host)
                }
                // 刚启动或刚恢复显示的窗口不会是最小化的，合组时再摆好位置，少隐藏一次。
                if !isReady { joining[index] = await restoreInBackground(joining[index], target: target, host: host) }
            }
            await StageGrouper.join(joining, host: host, permitted: permitted, own: own, trusted: trusted, restoring: restoring, preserving: other,
                                    landing: restoring ? nil : landing(joining, target: target))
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
            if let next = deferredActivation, next.app != target || (next.window ?? snapshots[target]?.window?.number) != snapshots[target]?.window?.number {
                resume(next)
            } else if !stageEnabled || snapshots[target].flatMap({ confirmedWindow(for: $0.pid) }) != nil {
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
                if let frame = contentFrame.map({ placement(of: number, in: $0) }), AX.frame(window) != frame { AX.setFrame(frame, of: window) }
                AX.setBool(false, kAXMinimizedAttribute, of: window)
                // 接管焦点时复用找回的窗口，避免对已失效的引用发起重开请求。
                original.ref = AXRef(element: window)
                snapshots[snapshot.bundleID] = AppSnapshot(bundleID: snapshot.bundleID, pid: pid, window: original, windows: snapshot.windows)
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
                resume(target)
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
              let frame = clientFrame, frame.contains(point), point.y - frame.minY < 64 else { return nil }
        return snapshot.window?.ref
    }

    func toggleZoom(window: AXRef) {
        guard mode == .stitched, !isSwitching, !isGrouping, !isDraggingHost, let start = clientFrame, let frame = contentFrame,
              let activeID, followedID == activeID, let snapshot = snapshots[activeID],
              NSWorkspace.shared.frontmostApplication?.processIdentifier == snapshot.pid,
              let current = snapshot.window, CFEqual(window.element, current.ref.element) else { return }
        let screen = Screens.visibleAXFrame(containing: frame)
        let target = fitted(Metrics.layout.toggleZoom(frame, in: screen, restoring: &restoreFrame))
        guard target != frame else { return }
        // 切换应用时沿用最终的布局，中间帧只负责显示。
        sharedOrigin = target.origin
        let end = placement(of: current.number, in: target)
        if boxArea != nil {
            boxArea = target
            // 底板收起后再回来时，按记下的大小认出它。
            if let number = current.number { boxes[number] = Box(area: target.size, size: end.size, isKnown: false) }
        }
        clientFrame = end
        lastMove = ProcessInfo.processInfo.systemUptime
        follow.zoom(from: start, to: end, content: (frame, target), animated: !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion)
    }

    private func handleFollow(_ event: FollowLoop.Event) {
        // 等待新窗口时仍跟随当前窗口，直到真正移交焦点。
        guard requestedID == nil, mode == .stitched, followedID == activeID else { return }
        switch event {
        case .zooming(let frame):
            delegate?.stitchApplyHost(mode: .stitched, frame: host(for: frame), dragging: false)
        case .moved(let frame, let dragging):
            if holdsFrame(frame) { return }
            if let area = boxArea, let old = clientFrame {
                if frame.size != old.size, NSEvent.pressedMouseButtons & 1 != 0 { isResizingBox = true }
                boxArea = Letterbox.follow(area, from: old, to: frame, resizedByUser: isResizingBox)
            }
            clientFrame = frame
            let content = contentFrame ?? frame
            sharedOrigin = content.origin
            lastMove = ProcessInfo.processInfo.systemUptime
            applyHost(dragging: dragging)
            alignStack(to: content, resizing: false)
        case .settled(let frame):
            guard !isDraggingHost, frame == clientFrame else { return }
            guard boxArea == nil ? !fitClient(from: frame) : !refitBox(from: frame) else { return }
            alignStack(to: contentFrame ?? frame, resizing: true)
            rememberCurrentSize()
        case .minimized:
            guard pendingWindow == nil else { return }
            hideHost()
        case .lost:
            guard pendingWindow == nil else { return }
            confirmClosed(attempts: 4)
        }
    }

    /// 窗口已关闭，但淡出动画期间还在屏幕上，等它消失再决定。
    private func confirmClosed(attempts: Int) {
        guard mode == .stitched, let activeID, followedID == activeID else { return }
        if let closingWindow, closingWindow == snapshots[activeID]?.window?.number { return }
        guard !closeActiveWindow() else { return }
        guard attempts > 0, let number = snapshots[activeID]?.window?.number, StageGrouper.onScreen([number])[number] != nil else {
            // 重新扫描会判断是换了窗口还是整个关闭。
            hideHost()
            return scan()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.08) { [weak self] in
            if self?.activeID == activeID { self?.confirmClosed(attempts: attempts - 1) }
        }
    }

    func beginHostDrag() {
        guard mode == .stitched, requestedID == nil, let activeID, followedID == activeID,
              let window = snapshots[activeID]?.window else { return }
        let offset = boxedFrame.flatMap { window in boxArea.map { CGPoint(x: window.minX - $0.minX, y: window.minY - $0.minY) } } ?? .zero
        hostDrag = (window.ref, offset, LatestFrame())
        follow.boost()
    }

    /// 拖动底板时只向应用写入最新位置。底板跟随应用的实际移动，慢写入不会挡住位置采样。
    func dragHost(toAppKit frame: CGRect) {
        guard let hostDrag, requestedID == nil else { return }
        let content = Metrics.layout.client(in: Screens.toAX(frame)).origin
        let origin = CGPoint(x: content.x + hostDrag.offset.x, y: content.y + hostDrag.offset.y)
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
        // 松手时系统还会调整一次底板的前后，不等定期检查。
        if !stageEnabled { orderHost() }
    }

    func screensChanged() {
        guard mode == .stitched, let clientFrame else { return }
        if boxArea == nil { fitClient(from: clientFrame) } else { _ = refitBox(from: clientFrame) }
    }

    /// 刚调完大小就切换时，跟随循环可能还没发出停止移动的通知。
    private func rememberCurrentSize() {
        guard mode == .stitched, followedID == activeID, let size = contentFrame?.size,
              let known = knownSize, size != known,
              let activeID, let window = snapshots[activeID]?.window,
              !AX.bool(window.ref.element, "AXFullScreen") else { return }
        knownSize = size
        sharedWindowSize = size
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

    // MARK: - 应用列表

    /// 加入并切换到该应用；未运行时会启动它。
    /// `opening` 为否时只加入侧栏，不切换过去。
    func add(_ url: URL, dropped: AXRef? = nil, opening: Bool = true, at index: Int? = nil, relayed: Bool = false) {
        isRelayed = relayed
        guard let bundleID = Bundle(url: url)?.bundleIdentifier else {
            delegate?.stitchShowNotice("无法识别这个应用")
            return
        }
        guard bundleID != Bundle.main.bundleIdentifier else { return }
        if !apps.contains(where: { $0.id == bundleID }), delegate?.stitchTakeOver(bundleID, dropped: dropped != nil) == true { return }
        if dropped != nil, mode == .standalone, let host = dropHost {
            let content = Metrics.layout.client(in: Screens.toAX(host.frame))
            sharedOrigin = content.origin
            if sharedWindowSize == nil { sharedWindowSize = content.size }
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
            deferredActivation = CycleStop(app: bundleID)
        } else if AppScanner.runningApps().contains(where: { $0.bundleIdentifier == bundleID }) {
            pendingWindow = .locating(bundleID, dropped: dropped)
            scan()
        } else {
            activate(bundleID, relayed: relayed)
        }
    }

    /// 在当前台前放下，只解除托管，保留系统分组和窗口尺寸。
    func releaseToDesktop(_ id: String, at point: CGPoint) {
        guard !isGrouping else { return }
        guard let item = snapshots[id], NSRunningApplication(processIdentifier: item.pid) != nil else {
            removeFromList(id, restoreFocus: true)
            return
        }
        letGo(id)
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

    /// 只解除托管，不移动这个应用，也不改变前台。它是当前应用时，由侧栏里的下一个接上。
    func letGo(_ id: String) {
        let wasActive = activeID == id
        if wasActive {
            rememberCurrentSize()
            // 先停止跟随，避免底板和共用位置一起被拖到桌面。
            stopFollowing()
            activeID = nil
            clientFrame = nil
        }
        if let pid = snapshots[id]?.pid { grouped.removeValue(forKey: pid) }
        removeFromList(id, restoreFocus: false)
        if wasActive {
            if let next = apps.first(where: canShow), let snapshot = snapshots[next.id], let window = snapshot.window {
                activeID = next.id
                hiddenByUs.removeValue(forKey: snapshot.pid)
                NSRunningApplication(processIdentifier: snapshot.pid)?.unhide()
                alignWindow(window)
                delegate?.stitchDidChange()
            } else {
                // 侧栏里只剩没打开的应用，焦点留在这个窗口，避免系统切到别的分组。
                if !apps.isEmpty, NSWorkspace.shared.frontmostApplication?.isHidden != false { NSApp.activate(ignoringOtherApps: true) }
                setMode(.standalone)
            }
        }
    }

    /// 退出应用，图标留在侧栏，点一下可以再启动。它正在显示时先换到下一个应用。
    func quit(_ id: String) {
        guard !isGrouping, !isSwitching else {
            delegate?.stitchShowNotice("正在整理窗口，请稍后再退出")
            return
        }
        guard let app = NSRunningApplication.runningApplications(withBundleIdentifier: id).first(where: { !$0.isTerminated }) else { return scan() }
        let pid = app.processIdentifier
        quitting.insert(id)
        Task { @MainActor in
            // 前台应用直接退出时，系统会换到别的分组，把这个窗口也收走。
            if activeID == id {
                if apps.contains(where: { $0.id != id && canShow($0) }) {
                    guard await switchAway(from: id, pid: pid) else {
                        quitting.remove(id)
                        delegate?.stitchShowNotice("没有切换到其他应用，请稍后再退出")
                        return
                    }
                } else {
                    showNext(after: id)
                }
            }
            let windows = StageGrouper.windowIDs(of: pid)
            app.terminate()
            for _ in 0..<100 {
                try? await Task.sleep(nanoseconds: 100_000_000)
                if app.isTerminated {
                    arrivals.remove(id)
                    inherited.remove(id)
                    scan()
                    // 等扫描处理完退出，再恢复平时的判断。
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                    quitting.remove(id)
                    return
                }
                // 应用在询问是否保存，藏着就看不到了。
                if !StageGrouper.windowIDs(of: pid).subtracting(windows).isEmpty { return activate(id) }
            }
            delegate?.stitchShowNotice("「\(app.localizedName ?? "应用")」还没有退出，可能在等你确认")
        }
    }

    /// 换到侧栏里的下一个应用，等 `id` 已经藏好再返回。
    private func switchAway(from id: String, pid: pid_t) async -> Bool {
        guard let next = apps.first(where: { $0.id != id && canShow($0) }) else { return false }
        activate(next.id)
        // 切换完成时它已经被隐藏，和平时切走一样。
        for _ in 0..<80 where activeID == id || isSwitching || isGrouping || hiddenByUs[pid] == nil {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        return activeID != id && apps.contains { $0.id == id }
    }

    /// 悄悄移交给另一个窗口：应用保持隐藏，前台不变。它正在显示时先换到下一个应用。
    ///
    /// `then` 收到应用路径，以及它是否仍由本应用隐藏着，接手的一方负责恢复显示。
    func handOver(_ id: String, then: @escaping (_ url: URL, _ hidden: Bool) -> Void) {
        guard !isGrouping, !isSwitching, let entry = apps.first(where: { $0.id == id })?.entry else {
            delegate?.stitchShowNotice("正在整理窗口，请稍后再移动")
            return
        }
        let url = URL(fileURLWithPath: entry.path)
        updateStageMode()
        // 没有运行，或者移来后还没用过，直接转手。
        guard let pid = snapshots[id]?.pid, !arrivals.contains(id) else {
            then(url, arrivals.remove(id) != nil)
            removeFromList(id, restoreFocus: false)
            return
        }
        Task { @MainActor in
            let isFront = NSWorkspace.shared.frontmostApplication?.processIdentifier == pid
            if activeID == id, isFront, apps.contains(where: { $0.id != id && canShow($0) }) {
                guard await switchAway(from: id, pid: pid) else {
                    delegate?.stitchShowNotice("没有切换到其他应用，请稍后再移动")
                    return
                }
            }
            // 唯一的应用移走后这个窗口随即关闭，直接交过去，不用先藏起来。
            if activeID == id, isFront, apps.count == 1 {
                then(url, false)
                return letGo(id)
            }
            // 从没合过组的窗口还是独立显示的，不用隐藏。
            if hiddenByUs[pid] != nil || activeID == id || grouped[pid] != nil { hide([pid]) }
            let app = NSRunningApplication(processIdentifier: pid)
            for _ in 0..<20 where hiddenByUs[pid] != nil && app?.isHidden == false { try? await Task.sleep(nanoseconds: 25_000_000) }
            let hidden = app?.isHidden == true
            guard apps.contains(where: { $0.id == id }) else { return }
            // 记录交出后，移出列表时不会再恢复显示。
            hiddenByUs.removeValue(forKey: pid)
            then(url, hidden)
            letGo(id)
        }
    }

    /// 接收从另一个窗口移来的应用。
    func receive(_ url: URL, hidden: Bool, opening: Bool, relayed: Bool) {
        guard let id = Bundle(url: url)?.bundleIdentifier else { return }
        if hidden { arrivals.insert(id) }
        inherited.insert(id)
        if !apps.contains(where: { $0.id == id }) {
            apps.append(HostedApp(entry: HostedAppEntry(bundleID: id, path: url.path), name: Self.displayName(url.path)))
            save()
            delegate?.stitchDidChange()
        }
        guard opening else { return scan() }
        guard !hidden, AppScanner.runningApps().contains(where: { $0.bundleIdentifier == id }) else { return activate(id, relayed: relayed) }
        isWaiting = false
        isRelayed = relayed
        delegate?.stitchDidFocus()
        pendingWindow = .locating(id, dropped: nil)
        scan()
    }

    /// 应用窗口现在的左上角。
    var clientOrigin: CGPoint? { mode == .stitched ? contentFrame?.origin : nil }

    /// 指定之后加入的应用显示在哪里。
    func place(at origin: CGPoint) { sharedOrigin = origin }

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
        if pendingWindow?.id == id { pendingWindow = nil }
        if requestedID == id { requestedID = nil }
        reveal(id)
        inherited.remove(id)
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

    private func save() { delegate?.stitchSave() }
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
