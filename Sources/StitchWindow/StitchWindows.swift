import AppKit
import StitchWindowCore

/// 主进程对全部窗口的管理。第一个窗口没有起名时就在主进程里，其余各由一个子进程显示。
@MainActor
final class StitchWindows {
    private final class Seat {
        let id: Int
        var entry: WindowEntry
        /// 为空时是主进程自己的窗口，或窗口已经退出，只留着分组。
        var process: WindowProcess?
        /// 正在换一个进程显示，其中是仍隐藏着的应用。
        var handover: [String]?

        init(id: Int, entry: WindowEntry) {
            self.id = id
            self.entry = entry
        }

        var ids: [String] { entry.hostedApps.map(\.bundleID) }
        /// 主进程的 Dock 图标只能叫 StitchWindow，起了名的窗口要由子进程显示。
        var isLocal: Bool { id == 0 && entry.name == nil }
    }

    let settings: AppSettings
    /// 主进程里的窗口，退出后为空。主进程继续运行，其他窗口仍要靠它接收快捷键、保存设置和使用辅助功能权限。
    private(set) var local: StitchWindow?
    private var seats: [Seat]
    /// 最近使用的窗口，快捷键对它起作用。
    private var current: Seat
    /// 正在等待原窗口交出的应用。
    private var moving: [String: Move] = [:]
    private struct Move {
        /// 要去的窗口，为空时新建。
        let target: Int?
        /// 用户在目标窗口里主动添加，移过去后要切换到它。
        let opening: Bool
    }
    private var nextID: Int
    var onChange: () -> Void = {}
    var showSettings: () -> Void = {}

    init(settings: AppSettings) {
        self.settings = settings
        seats = settings.preferences.windows.enumerated().map { Seat(id: $0.offset, entry: $0.element) }
        nextID = seats.count
        current = seats[0]
        if seats[0].isLocal { local = makeLocal() }
        WindowBundle.reset(in: settings.windowsFolder)
        settings.onShortcut = { [weak self] in self?.perform($0) }
    }

    private func perform(_ action: ShortcutAction) {
        let command: WindowCommand
        switch action {
        case .position(let position): command = .press(position: position)
        case .previous, .next: command = .cycle(forward: action == .next, throughWindows: settings.preferences.cyclesWindows)
        }
        send(command, to: current)
    }

    private func makeLocal() -> StitchWindow {
        let first = seats[0]
        let window = StitchWindow(settings: settings, entry: first.entry) { [weak self] in self?.handle($0, from: first) }
        window.onChange = { [weak self] in self?.onChange() }
        return window
    }

    /// 窗口正在运行。退出的窗口仍在 `seats` 里，可以从菜单栏重新打开。
    private func isOpen(_ seat: Seat) -> Bool { seat.process != nil || (seat.id == 0 && local != nil) }
    private func hasOthersOpen(than seat: Seat) -> Bool { seats.contains { $0 !== seat && isOpen($0) } }
    var openCount: Int { seats.filter(isOpen).count }

    /// 快捷键设置页显示的应用。
    var shownApps: [HostedApp] {
        current.entry.hostedApps.map { HostedApp(entry: $0, name: StitchController.displayName($0.path)) }
    }

    func start() {
        refresh()
        let (lead, resting) = putAside()
        current = lead
        if local == nil { NSApp.setActivationPolicy(.accessory) }
        // 只有一个窗口在启动时取得前台，其他窗口等用户切到其中的应用时再出现，避免启动时来回跳动。
        for (seat, rest) in zip(seats, resting) {
            let isWaiting = seat !== lead
            if seat.id == 0, let local {
                local.perform(.start(seat.entry, waiting: isWaiting, origin: rest.origin, hidden: rest.hidden, parked: rest.isParked), relayed: false)
            } else {
                launch(seat, waiting: isWaiting, origin: rest.origin, hidden: rest.hidden, parked: rest.isParked)
            }
        }
    }

    /// 启动时一个窗口的应用怎样收着。
    private struct Rest {
        var origin: CGPoint?
        var hidden: [String] = []
        var isParked = false
    }

    /// 上次退出时应用都恢复了显示，会堆在台前调度的缩略图里。启动时先藏好，用到时再合组。
    /// 返回要取得前台的窗口。它原来就在台前的应用留着不动。
    private func putAside() -> (lead: Seat, resting: [Rest]) {
        guard StageGrouper.enabled, AX.isTrusted else { return (seats[0], seats.map { _ in Rest() }) }
        let running = Dictionary(AppScanner.runningApps().map { ($0.bundleIdentifier ?? "", $0) }) { first, _ in first }
        let members = seats.map { $0.ids.compactMap { running[$0] } }
        let staged = StageGrouper.stagedApp(among: Set(members.joined().map(\.processIdentifier)))
        let index = members.firstIndex { $0.contains { $0.processIdentifier == staged } } ?? 0
        // 底板停在应用窗口原来的位置。隐藏后有的应用读不到窗口，要先读完全部位置。
        let origins = zip(seats, members).map { AppScanner.windowOrigin(of: $1, size: $0.entry.sharedWindowSize) }
        let resting = members.indices.map { position -> Rest in
            let isLead = position == index
            // 没有窗口可以停放的分组保持原样，否则应用藏起来以后没有入口。
            guard isLead || (origins[position] != nil && seats[position].entry.sharedWindowSize != nil) else { return Rest() }
            let kept = isLead ? members[position].first { $0.processIdentifier == staged } ?? members[position].first : nil
            let others = members[position].filter { $0 != kept }
            others.forEach { $0.hide() }
            // 应用还在台前时，底板从缩略图加进来，应用留在原位。
            return Rest(origin: origins[position], hidden: others.compactMap(\.bundleIdentifier), isParked: !isLead || staged != nil)
        }
        return (seats[index], resting)
    }

    /// 子进程收到管道关闭后恢复各自隐藏的应用再退出。等它们结束，更新后重新打开时不会有两份在运行。
    /// `relaunching` 时应用保持隐藏，由重新打开的 StitchWindow 接着管理。关闭台前调度时没有缩略图作为入口，仍要恢复。
    func shutdown(relaunching: Bool = false) {
        let keepsHidden = relaunching && StageGrouper.enabled
        let running = seats.compactMap(\.process)
        for process in running {
            if keepsHidden { process.send(.retire) }
            process.finish()
        }
        local?.shutdown(handingOver: keepsHidden)
        let deadline = Date(timeIntervalSinceNow: 2)
        while running.contains(where: \.isRunning), Date() < deadline { usleep(20_000) }
    }

    /// 外观或窗口列表变化后告诉所有窗口。
    func refresh() {
        for seat in seats {
            let update = WindowCommand.update(theme: settings.preferences.theme, others: others(than: seat), release: settings.updates.pending)
            deliver(update, to: seat)
        }
    }

    private func others(than seat: Seat) -> [WindowSummary] {
        seats.filter { $0 !== seat && !($0.id == 0 && $0.ids.isEmpty) }
            .map { WindowSummary(id: $0.id, title: $0.entry.title, apps: $0.ids) }
    }

    // MARK: - 与窗口往来

    private func launch(
        _ seat: Seat, waiting: Bool, origin: CGPoint? = nil, hidden: [String] = [], parked: Bool = false, replacing: Bool = false
    ) {
        guard !isOpen(seat) else { return }
        if seat.isLocal, !replacing {
            NSApp.setActivationPolicy(.regular)
            local = makeLocal()
            refresh()
            local?.perform(.start(seat.entry, waiting: waiting, origin: origin, hidden: hidden, parked: parked), relayed: false)
            return
        }
        do {
            // 窗口关闭或换了进程以后，原进程的消息不再有效。
            weak var opened: WindowProcess?
            let process = try WindowProcess(
                executable: WindowBundle.executable(
                    for: seat.entry, id: seat.id, distinct: !others(than: seat).isEmpty, in: settings.windowsFolder
                ),
                onReport: { [weak self, weak seat] in
                    if let self, let seat, let opened, seat.process === opened { self.handle($0, from: seat) }
                },
                onExit: { [weak self, weak seat] crashed in
                    if let self, let seat, let opened, seat.process === opened { self.exited(seat, crashed: crashed) }
                }
            )
            opened = process
            seat.process = process
        } catch {
            hidden.forEach(Self.reveal)
            return settings.onNotice("无法打开窗口：\(error.localizedDescription)")
        }
        seat.process?.send(.start(seat.entry, waiting: waiting, origin: origin, hidden: hidden, parked: parked))
        refresh()
    }

    private func send(_ command: WindowCommand, to seat: Seat) {
        // 启动后会自己来到前台，不需要再发「显示」。
        guard isOpen(seat) else { return launch(seat, waiting: false) }
        deliver(command, to: seat)
    }

    /// 只送给正在运行的窗口。
    private func deliver(_ command: WindowCommand, to seat: Seat) {
        if let process = seat.process { process.send(command) } else if seat.id == 0 { local?.perform(command, relayed: false) }
    }

    /// 恢复显示没有窗口接手的应用。
    private static func reveal(_ id: String) {
        NSRunningApplication.runningApplications(withBundleIdentifier: id).forEach { $0.unhide() }
    }

    private func handle(_ report: WindowReport, from seat: Seat) {
        switch report {
        case .changed(let entry):
            guard seats.contains(where: { $0 === seat }), seat.entry != entry else { return }
            let isEmptied = entry.hostedApps.isEmpty && !seat.entry.hostedApps.isEmpty
            let isRenamed = entry.dockName != seat.entry.dockName
            seat.entry = entry
            save()
            refresh()
            // 刚用「新建窗口」建的空窗口不会走到这里，留着等加入应用。
            if isEmptied {
                // 窗口可能还在处理移出，等它完成再关闭。
                DispatchQueue.main.async { [weak self] in
                    if seat.entry.hostedApps.isEmpty { self?.closeEmptied(seat) }
                }
            }
            // 窗口可能还在处理这次点击，等它完成再换进程。
            if isRenamed { DispatchQueue.main.async { [weak self] in self?.replace(seat) } }
        case .retired(let hidden):
            seat.handover = hidden
            seat.process?.finish()
        case .emptied: closeEmptied(seat)
        case .focused:
            guard current !== seat, seats.contains(where: { $0 === seat }) else { return }
            current = seat
            // 设置里的快捷键页按当前窗口显示应用。
            onChange()
        case .open: open()
        case .close: close(seat)
        case .move(let id, let target): move(id, from: seat, to: target)
        case .claim(let id, let dropped):
            guard let owner = seats.first(where: { $0 !== seat && $0.ids.contains(id) }) else { return }
            if dropped { return release(id, from: owner) }
            move(id, from: owner, to: seat.id, opening: true)
        case .handedOver(let id, let path, let origin, let hidden):
            guard let move = moving.removeValue(forKey: id) else { return }
            // 唯一的应用移走后原窗口随即关闭，这时才需要切到目标窗口。
            receive(HostedAppEntry(bundleID: id, path: path), for: move, from: seat, origin: origin, hidden: hidden,
                    opening: move.opening || (seat.ids == [id] && !hidden))
        case .showSettings: showSettings()
        case .installUpdate: settings.updates.install()
        // 请求来自窗口自己的菜单，等它处理完这次点击再收起。
        case .quit: DispatchQueue.main.async { [weak self] in self?.quit(seat) }
        case .notice(let text): settings.onNotice(text)
        }
    }

    private func save() { settings.save(windows: seats.map(\.entry)) }

    // MARK: - 新建、退出和关闭

    /// 用户再次打开 StitchWindow。第一个窗口退出后，这样可以让它回来。
    func reopen() {
        let first = seats[0]
        send(.show, to: isOpen(first) || !first.entry.hostedApps.isEmpty ? first : current)
        // 系统把主进程当作要重新打开的应用，会让它的图标回到 Dock。
        if local == nil { hideDockIcon() }
    }

    func open() {
        // 已经有空窗口时直接用它。
        if let empty = seats.first(where: { $0.entry.hostedApps.isEmpty }) {
            current = empty
            return send(.show, to: empty)
        }
        append(WindowEntry(), origin: nil)
    }

    /// `waiting` 时不改变前台。开启台前调度时新窗口停在左侧缩略图里，关闭时等用户点它的 Dock 图标或其中的应用再出现。
    private func append(_ entry: WindowEntry, origin: CGPoint?, waiting: Bool = false, hidden: [String] = []) {
        let seat = Seat(id: nextID, entry: entry)
        nextID += 1
        seats.append(seat)
        if !waiting { current = seat }
        save()
        launch(seat, waiting: waiting, origin: origin, hidden: hidden, parked: waiting)
        onChange()
    }

    /// 还有别的窗口在用时，空了的窗口自动关闭。只剩它一个时留下来显示欢迎页。
    private func closeEmptied(_ seat: Seat) {
        guard seats.contains(where: { $0 === seat }), hasOthersOpen(than: seat) else { return }
        close(seat)
    }

    /// 退出一个窗口，它的分组和名称留着。最后一个窗口退出时结束整个应用。
    private func quit(_ seat: Seat) {
        guard isOpen(seat) else { return }
        guard hasOthersOpen(than: seat) else { return NSApp.terminate(nil) }
        // 子进程收拾好以后由 `exited` 接着处理。
        if let process = seat.process { return process.finish() }
        stopLocal()
        settle(without: seat)
    }

    /// 退出主进程里的窗口。没有别的窗口时返回假，由调用者结束整个应用。
    func quitLocal() -> Bool {
        guard local != nil, hasOthersOpen(than: seats[0]) else { return false }
        quit(seats[0])
        return true
    }

    /// 从 Dock 或用 ⌘Q 退出子进程时，也会走到这里。
    private func exited(_ seat: Seat, crashed: Bool) {
        seat.process = nil
        if let hidden = seat.handover {
            seat.handover = nil
            return takeOver(seat, hidden: hidden)
        }
        // 空窗口没有可以保留的分组。主进程的位置一直留着，下次新建窗口时先用它。
        if seat.entry.hostedApps.isEmpty {
            if seat.id == 0 { seat.entry = WindowEntry() } else { seats.removeAll { $0 === seat } }
        }
        settle(without: seat, crashed: crashed)
    }

    /// 关闭窗口会解散分组，里面的应用继续运行。
    private func close(_ seat: Seat) {
        if seat.id == 0, seat.process == nil {
            // 最后一个应用正在移出分组时，等它完成。
            if local?.controller.isGrouping == true {
                return DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in self?.close(seat) }
            }
            stopLocal()
        } else {
            seat.process?.finish()
            seat.process = nil
        }
        if seat.id == 0 { seat.entry = WindowEntry() } else { seats.removeAll { $0 === seat } }
        settle(without: seat)
    }

    /// 系统可能绕过本应用改变显示方式，这时直接设成相同的值不起作用。
    private func hideDockIcon() {
        NSApp.setActivationPolicy(.regular)
        NSApp.setActivationPolicy(.accessory)
    }

    /// 收起主进程的窗口。没有窗口时，主进程也不该在 Dock 里留下图标。
    @discardableResult
    private func stopLocal(handingOver: Bool = false) -> [String] {
        guard let window = local else { return [] }
        let hidden = window.shutdown(handingOver: handingOver)
        local = nil
        NSApp.setActivationPolicy(.accessory)
        return hidden
    }

    /// 进程启动后 Dock 图标的名称就不能再改，改名后换一个进程显示这个窗口。
    private func replace(_ seat: Seat) {
        guard isOpen(seat), seats.contains(where: { $0 === seat }) else { return }
        if let process = seat.process { return process.send(.retire) }
        takeOver(seat, hidden: stopLocal(handingOver: true))
    }

    /// 正在使用的应用仍在前台，新的窗口直接贴上去，不切换应用。
    ///
    /// 清空名称后也不搬回主进程。主进程的图标刚回到 Dock 时，台前调度会重新安排它的窗口，随后的点击会落到桌面上。
    private func takeOver(_ seat: Seat, hidden: [String]) {
        launch(seat, waiting: false, hidden: hidden, replacing: true)
        if !isOpen(seat) { settle(without: seat, crashed: true) }
    }

    /// 一个窗口退出或关闭以后，让其余窗口接着工作。
    private func settle(without seat: Seat, crashed: Bool = false) {
        // 快捷键不能再送到它那里，否则会把它重新打开。
        if current === seat, let next = seats.first(where: { $0 !== seat && isOpen($0) }) { current = next }
        save()
        refresh()
        onChange()
        // 意外退出时留着菜单栏图标，用户还能重新打开。
        if openCount == 0, !crashed { NSApp.terminate(nil) }
    }

    // MARK: - 在窗口之间移动应用

    /// 默认只改归属，不改变前台，应用等用户切到目标窗口时才显示。
    private func move(_ id: String, from owner: Seat, to target: Int?, opening: Bool = false) {
        guard owner.id != target, let app = owner.entry.hostedApps.first(where: { $0.bundleID == id }) else { return }
        let move = Move(target: target, opening: opening)
        if !isOpen(owner) {
            receive(app, for: move, from: owner, origin: nil, hidden: false, opening: opening)
            return release(id, from: owner)
        }
        moving[id] = move
        send(.handOver(id: id), to: owner)
    }

    private func release(_ id: String, from owner: Seat) {
        if isOpen(owner) { return send(.letGo(id: id), to: owner) }
        owner.entry.hostedApps.removeAll { $0.bundleID == id }
        save()
        refresh()
        if owner.entry.hostedApps.isEmpty { closeEmptied(owner) }
    }

    private func receive(_ app: HostedAppEntry, for move: Move, from source: Seat, origin: CGPoint?, hidden: Bool, opening: Bool) {
        // 等待原窗口交出期间，目标窗口可能已经关闭。
        if let target = move.target, let seat = seats.first(where: { $0.id == target }) {
            if opening { current = seat }
            guard !isOpen(seat) else {
                return send(.receive(path: app.path, hidden: hidden, opening: opening), to: seat)
            }
            seat.entry.hostedApps.append(app)
            save()
            return launch(seat, waiting: !opening, hidden: hidden ? [app.bundleID] : [])
        }
        // 与原窗口错开一点，切过去时才看得出是两个窗口。
        append(
            WindowEntry(hostedApps: [app], sharedWindowSize: source.entry.sharedWindowSize),
            origin: origin.map { CGPoint(x: $0.x + 28, y: $0.y + 28) }, waiting: !opening, hidden: hidden ? [app.bundleID] : []
        )
    }

    // MARK: - 菜单

    /// 菜单栏和主进程的 Dock 菜单共用。只有一个窗口时不列出窗口。
    func menuItems() -> [NSMenuItem] {
        let listed = seats.filter { $0.id != 0 || !$0.entry.hostedApps.isEmpty }
        var items: [NSMenuItem] = listed.count < 2
            ? [ActionItem("显示 StitchWindow") { [weak self] in
                if let self { self.send(.show, to: listed.first ?? self.seats[0]) }
            }]
            : listed.map { seat in
                ActionItem(isOpen(seat) ? seat.entry.title : "重新打开「\(seat.entry.title)」", isOn: seat === current) { [weak self] in self?.send(.show, to: seat) }
            }
        items.append(.separator())
        items.append(ActionItem("新建窗口") { [weak self] in self?.open() })
        return items
    }
}

extension WindowEntry {
    /// 菜单里对窗口的称呼。
    @MainActor var title: String { name ?? automaticTitle }

    /// 没有起名时用里面的应用称呼。
    @MainActor var automaticTitle: String {
        let names = hostedApps.map { StitchController.displayName($0.path) }
        if names.isEmpty { return "空窗口" }
        return names.prefix(3).joined(separator: "、") + (names.count > 3 ? " 等 \(names.count) 个" : "")
    }
}

/// 窗口进程的入口，一个只有名称和图标的应用包，内容是指向应用自己的链接。
///
/// Dock 用应用包的文件名作为图标名称，台前调度的缩略图用应用包的图标，都在进程启动时读取，没有接口可以修改。
/// 运行的仍是同一个可执行文件，签名、权限和更新都不受影响。
@MainActor
enum WindowBundle {
    /// 应用自己的位置。用户可能从固定在 Dock 里的窗口图标打开，那时 `Bundle.main` 是入口而不是应用。
    /// 入口会在启动时清掉，要在那之前确定。
    static let app: URL = {
        guard let executable = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return Bundle.main.bundleURL }
        let app = executable.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return app.pathExtension == "app" ? app : Bundle.main.bundleURL
    }()

    /// 子进程的可执行文件。无法建立入口时直接使用应用自己的，只是名称和图标不变。
    static func executable(for entry: WindowEntry, id: Int, distinct: Bool, in folder: URL?) -> URL? {
        guard let name = Bundle.main.executableURL?.lastPathComponent else { return nil }
        guard let folder, app.pathExtension == "app" else { return Bundle.main.executableURL }
        // 两个分组可以同名，各用一个文件夹。
        let place = folder.appending(path: String(id))
        let bundle = place.appending(path: (entry.dockName ?? "StitchWindow") + ".app")
        let files = FileManager.default
        do {
            try? files.removeItem(at: place)
            try files.createDirectory(at: bundle, withIntermediateDirectories: true)
            try files.createSymbolicLink(at: bundle.appending(path: "Contents"), withDestinationURL: app.appending(path: "Contents"))
        } catch { return app.appending(path: "Contents/MacOS/\(name)") }
        // 系统不会经过链接去读应用的图标，不写入就显示空白图标。
        let image = DockIcon.image(for: entry.hostedApps.map(\.path), distinct: distinct) ?? NSWorkspace.shared.icon(forFile: app.path)
        if let icon = bitmap(image) {
            NSWorkspace.shared.setIcon(icon, forFile: bundle.path)
        }
        return bundle.appending(path: "Contents/MacOS/\(name)")
    }

    /// 直接写入矢量绘制的图标时，系统会生成全部尺寸，每个窗口多等约 0.4 秒。缩略图旁的图标只用到 128 像素。
    private static func bitmap(_ image: NSImage) -> NSImage? {
        let side = 256
        guard let pixels = NSBitmapImageRep(
            bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8, samplesPerPixel: 4,
            hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0
        ) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: pixels)
        image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        let icon = NSImage(size: pixels.size)
        icon.addRepresentation(pixels)
        return icon
    }

    /// 清掉上次运行留下的入口。
    static func reset(in folder: URL?) {
        _ = app
        if let folder { try? FileManager.default.removeItem(at: folder) }
    }
}

/// 显示一个窗口的子进程。消息经标准输入和输出传递，其他应用无法插入，任何一方退出时管道随之关闭。
@MainActor
final class WindowProcess {
    static let argument = "--window"

    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    var isRunning: Bool { process.isRunning }

    init(executable: URL?, onReport: @escaping (WindowReport) -> Void, onExit: @escaping @MainActor (_ crashed: Bool) -> Void) throws {
        process.executableURL = executable
        process.arguments = [Self.argument]
        process.standardInput = input
        process.standardOutput = output
        process.terminationHandler = { process in
            let crashed = process.terminationReason == .uncaughtSignal
            DispatchQueue.main.async { MainActor.assumeIsolated { onExit(crashed) } }
        }
        output.fileHandleForReading.listen(onReport)
        try process.run()
        // 子进程已经退出时，写入不能让主进程一起结束。
        _ = fcntl(input.fileHandleForWriting.fileDescriptor, F_SETNOSIGPIPE, 1)
    }

    func send(_ command: WindowCommand) {
        guard let data = try? WindowLink.encode(command) else { return }
        try? input.fileHandleForWriting.write(contentsOf: data)
    }

    /// 关闭管道，子进程收拾好以后自己退出。
    func finish() { try? input.fileHandleForWriting.close() }
}

extension FileHandle {
    /// 在主线程依次处理收到的消息。对方关闭后调用 `onEnd`。
    @MainActor
    func listen<T: Decodable & Sendable>(_ onMessage: @escaping @MainActor (T) -> Void, onEnd: @escaping @MainActor () -> Void = {}) {
        let handler = MessageHandler(onMessage, onEnd)
        readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil }
            DispatchQueue.main.async { MainActor.assumeIsolated { handler.receive(data) } }
        }
    }
}

@MainActor
private final class MessageHandler<T: Decodable & Sendable> {
    private var reader = WindowLink.Reader<T>()
    private let onMessage: @MainActor (T) -> Void
    private let onEnd: @MainActor () -> Void

    init(_ onMessage: @escaping @MainActor (T) -> Void, _ onEnd: @escaping @MainActor () -> Void) {
        self.onMessage = onMessage
        self.onEnd = onEnd
    }

    func receive(_ data: Data) {
        if data.isEmpty { onEnd() } else { reader.read(data).forEach(onMessage) }
    }
}
