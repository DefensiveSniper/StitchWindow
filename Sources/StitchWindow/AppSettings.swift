import Foundation
import ServiceManagement
import StitchWindowCore

/// 所有窗口共用的设置、快捷键和更新。只有主进程读写文件和登记快捷键，其他窗口的进程只用到外观。
@MainActor
final class AppSettings {
    private(set) var preferences: Preferences

    /// 还没有保存过任何设置，用来决定是否显示开场引导。
    let isFirstRun: Bool
    private let file: PreferencesFile?
    private lazy var hotKeys = HotKeys { [weak self] in self?.onShortcut($0) }

    var onShortcut: (ShortcutAction) -> Void = { _ in }
    var onChange: () -> Void = {}
    var onNotice: (String) -> Void = { _ in }

    init(file: PreferencesFile) {
        self.file = file
        // 损坏的文件会在读取时移走，要先判断。
        isFirstRun = !file.exists
        preferences = file.read()
    }

    /// 其他窗口的进程使用，不接触文件。
    init(theme: Theme) {
        file = nil
        isFirstRun = false
        preferences = Preferences()
        preferences.theme = theme
    }

    /// 配置文件旁边的文件夹，放窗口进程的入口。
    var windowsFolder: URL? { file?.url.deletingLastPathComponent().appending(path: "Windows") }

    /// 主进程改了外观。
    func follow(theme: Theme) { preferences.theme = theme }

    /// 开场引导结束、开始管理真实窗口时调用。
    func start() {
        hotKeys.apply(preferences.shortcutActions)
        updates.setAutomatic(preferences.checksForUpdates)
        usage.setEnabled(preferences.sharesUsage)
    }

    func save(windows: [WindowEntry]) {
        preferences.windows = windows
        save()
    }

    /// 看完或跳过开场引导后写入配置文件，之后不再出现。
    func finishFirstRun() { save() }

    private func save() {
        do {
            try file?.write(preferences)
        } catch {
            onNotice("设置保存失败：\(error.localizedDescription)")
        }
    }

    // MARK: - 外观、更新和统计

    func setTheme(_ theme: Theme) {
        preferences.theme = theme
        save()
        onChange()
    }

    private(set) lazy var updates = UpdateChecker { [weak self] in self?.updatesChanged() }

    func setChecksForUpdates(_ enabled: Bool) {
        preferences.checksForUpdates = enabled
        save()
        updates.setAutomatic(enabled)
        onChange()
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
        onChange()
    }

    private func updatesChanged() {
        onChange()
        if let problem = updates.problem, case .available = updates.state { onNotice(problem) }
    }

    // MARK: - 快捷键

    /// 面板打开期间由本应用接收这些按键，关闭时必须传空归还。
    func captureKeys(_ keys: [Int: () -> Void]?, for owner: AnyObject) { hotKeys.capture(keys, for: owner) }

    /// 修改快捷键，`nil` 表示清除。不能使用时返回原因，并保持原样。
    func setShortcut(_ shortcut: Shortcut?, for action: ShortcutAction) -> String? {
        if let shortcut {
            switch shortcut.problem {
            case .needsModifier: return "需搭配 ⌘ ⌥ 或 ⌃"
            case .commonCommand: return "通用操作，不能占用"
            case nil: break
            }
            switch preferences.action(using: shortcut, except: action) {
            case .position(let other): return "与第 \(other + 1) 个重复"
            case .previous: return "与「上一个」重复"
            case .next: return "与「下一个」重复"
            case nil: break
            }
            guard HotKeys.isAvailable(shortcut) else { return "系统已占用" }
        }
        preferences.set(shortcut, for: action)
        save()
        hotKeys.apply(preferences.shortcutActions)
        return nil
    }

    var usesStandardShortcuts: Bool { preferences.shortcuts == .standard && preferences.cycleShortcuts == .standard }

    func resetShortcuts() {
        preferences.shortcuts = .standard
        preferences.cycleShortcuts = .standard
        save()
        hotKeys.apply(preferences.shortcutActions)
    }

    func setCyclesWindows(_ enabled: Bool) {
        preferences.cyclesWindows = enabled
        save()
    }

    /// 录制快捷键期间，已有的快捷键暂时失效。
    func setRecordingShortcut(_ isRecording: Bool) {
        if isRecording { hotKeys.suspend() } else { hotKeys.resume() }
    }

    // MARK: - 登录时启动

    var opensAtLogin: Bool { SMAppService.mainApp.status == .enabled }

    func setOpensAtLogin(_ enabled: Bool) throws {
        if enabled {
            try SMAppService.mainApp.register()
        } else {
            try SMAppService.mainApp.unregister()
        }
    }
}
