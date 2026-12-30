import AppKit
import StitchWindowCore

/// 主进程对全部窗口的管理。第一个窗口就在主进程里，其余各由一个子进程显示。
@MainActor
final class StitchWindows {
    private final class Seat {
        let id: Int
        var entry: WindowEntry
        /// 为空时是主进程自己的窗口，或子进程已经退出。
        var process: WindowProcess?

        init(id: Int, entry: WindowEntry) {
            self.id = id
            self.entry = entry
        }

        /// 菜单里用里面的应用称呼窗口。
        @MainActor var title: String {
            let names = entry.hostedApps.map { StitchController.displayName($0.path) }
            if names.isEmpty { return "空窗口" }
            return names.prefix(3).joined(separator: "、") + (names.count > 3 ? " 等 \(names.count) 个" : "")
        }

        var ids: [String] { entry.hostedApps.map(\.bundleID) }
    }

    let settings: AppSettings
    private(set) var local: StitchWindow!
    private var seats: [Seat]
    /// 最近使用的窗口，快捷键对它起作用。
    private var current: Seat
    /// 正在等待原窗口交出的应用，以及要去的窗口。目标为空时新建窗口。
    private var moving: [String: Int?] = [:]
    private var nextID: Int
    var onChange: () -> Void = {}
    var showSettings: () -> Void = {}

    init(settings: AppSettings) {
        self.settings = settings
        seats = settings.preferences.windows.enumerated().map { Seat(id: $0.offset, entry: $0.element) }
        nextID = seats.count
        current = seats[0]
        let first = seats[0]
        local = StitchWindow(settings: settings, entry: first.entry) { [weak self] in self?.handle($0, from: first) }
        local.onChange = { [weak self] in self?.onChange() }
        settings.onShortcut = { [weak self] in
            if let self { self.send(.press(position: $0), to: self.current) }
        }
    }

    /// 快捷键设置页显示的应用。
    var shownApps: [HostedApp] {
        current.entry.hostedApps.map { HostedApp(entry: $0, name: StitchController.displayName($0.path)) }
    }

    func start() {
        refresh()
        // 只有第一个窗口在启动时取得前台，其他窗口等用户切到其中的应用时再出现，避免启动时来回跳动。
        local.perform(.start(seats[0].entry, waiting: false, origin: nil), relayed: false)
        for seat in seats.dropFirst() { launch(seat, waiting: true) }
    }

    /// 子进程收到管道关闭后恢复各自隐藏的应用再退出。等它们结束，更新后重新打开时不会有两份在运行。
    func shutdown() {
        let running = seats.compactMap(\.process)
        running.forEach { $0.finish() }
        local.controller.shutdown()
        let deadline = Date(timeIntervalSinceNow: 2)
        while running.contains(where: \.isRunning), Date() < deadline { usleep(20_000) }
    }

    /// 外观或窗口列表变化后告诉所有窗口。
    func refresh() {
        let all = seats.map { WindowSummary(id: $0.id, title: $0.title, apps: $0.ids) }
        for seat in seats {
            let others = all.filter { $0.id != seat.id && !(($0.id == 0) && $0.apps.isEmpty) }
            let update = WindowCommand.update(theme: settings.preferences.theme, others: others)
            if seat.id == 0 { local.perform(update, relayed: false) } else { seat.process?.send(update) }
        }
    }

    // MARK: - 与窗口往来

    private func launch(_ seat: Seat, waiting: Bool, origin: CGPoint? = nil) {
        guard seat.id != 0, seat.process == nil else { return }
        do {
            seat.process = try WindowProcess(
                onReport: { [weak self, weak seat] in
                    if let self, let seat { self.handle($0, from: seat) }
                },
                // 用户可以从 Dock 退出单个窗口。应用列表仍保留，下次启动或从菜单选中时恢复。
                onExit: { [weak seat] in seat?.process = nil }
            )
        } catch {
            return settings.onNotice("无法打开窗口：\(error.localizedDescription)")
        }
        seat.process?.send(.start(seat.entry, waiting: waiting, origin: origin))
        refresh()
    }

    private func send(_ command: WindowCommand, to seat: Seat) {
        if seat.id == 0 { return local.perform(command, relayed: false) }
        // 启动后会自己来到前台，不需要再发「显示」。
        if seat.process == nil { launch(seat, waiting: false) } else { seat.process?.send(command) }
    }

    private func handle(_ report: WindowReport, from seat: Seat) {
        switch report {
        case .changed(let entry):
            guard seats.contains(where: { $0 === seat }), seat.entry != entry else { return }
            seat.entry = entry
            save()
            refresh()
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
            // 台前调度只能移出当前显示的分组里的应用，而用户现在看着的是另一个窗口。
            if StageGrouper.enabled, owner.id == 0 || owner.process != nil {
                return settings.onNotice("它在「\(owner.title)」里，切到那个窗口后右键图标可以移过来")
            }
            move(id, from: owner, to: seat.id)
        case .handedOver(let id, let path, let origin):
            guard let target = moving.removeValue(forKey: id) else { return }
            receive(HostedAppEntry(bundleID: id, path: path), in: target, from: seat, origin: origin)
        case .showSettings: showSettings()
        case .notice(let text): settings.onNotice(text)
        }
    }

    private func save() { settings.save(windows: seats.map(\.entry)) }

    // MARK: - 新建和关闭

    func open() {
        // 已经有空窗口时直接用它。
        if let empty = seats.first(where: { $0.entry.hostedApps.isEmpty }) {
            current = empty
            return send(.show, to: empty)
        }
        append(WindowEntry(), origin: nil)
    }

    private func append(_ entry: WindowEntry, origin: CGPoint?) {
        let seat = Seat(id: nextID, entry: entry)
        nextID += 1
        seats.append(seat)
        current = seat
        save()
        launch(seat, waiting: false, origin: origin)
        onChange()
    }

    /// 关闭窗口只解除托管，里面的应用继续运行。
    private func close(_ seat: Seat) {
        // 主进程还要管理菜单栏和快捷键，它的窗口清空后留作下一个新窗口。
        guard seat.id != 0 else {
            local.perform(.close, relayed: false)
            if let next = seats.dropFirst().first { current = next }
            return onChange()
        }
        seats.removeAll { $0 === seat }
        seat.process?.finish()
        if current === seat { current = seats[0] }
        save()
        refresh()
        onChange()
    }

    // MARK: - 在窗口之间移动应用

    private func move(_ id: String, from owner: Seat, to target: Int?) {
        guard owner.id != target, let app = owner.entry.hostedApps.first(where: { $0.bundleID == id }) else { return }
        if owner.id != 0, owner.process == nil {
            release(id, from: owner)
            return receive(app, in: target, from: owner, origin: nil)
        }
        moving[id] = .some(target)
        send(.handOver(id: id), to: owner)
    }

    private func release(_ id: String, from owner: Seat) {
        if owner.id == 0 || owner.process != nil { return send(.letGo(id: id), to: owner) }
        owner.entry.hostedApps.removeAll { $0.bundleID == id }
        save()
        refresh()
    }

    private func receive(_ app: HostedAppEntry, in target: Int?, from source: Seat, origin: CGPoint?) {
        // 等待系统移出分组期间，目标窗口可能已经关闭。
        if let target, let seat = seats.first(where: { $0.id == target }) {
            current = seat
            if seat.id != 0, seat.process == nil {
                seat.entry.hostedApps.append(app)
                save()
                return launch(seat, waiting: false)
            }
            return send(.add(path: app.path), to: seat)
        }
        // 刚移出来的应用还在原来的位置，错开一点才看得出是两个窗口。
        append(
            WindowEntry(hostedApps: [app], sharedWindowSize: source.entry.sharedWindowSize),
            origin: origin.map { CGPoint(x: $0.x + 28, y: $0.y + 28) }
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
                ActionItem(seat.title, isOn: seat === current) { [weak self] in self?.send(.show, to: seat) }
            }
        items.append(.separator())
        items.append(ActionItem("新建窗口") { [weak self] in self?.open() })
        return items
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

    init(onReport: @escaping (WindowReport) -> Void, onExit: @escaping () -> Void) throws {
        process.executableURL = Bundle.main.executableURL
        process.arguments = [Self.argument]
        process.standardInput = input
        process.standardOutput = output
        process.terminationHandler = { _ in DispatchQueue.main.async { MainActor.assumeIsolated(onExit) } }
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
