import AppKit

/// 程序入口。只允许运行一个实例由 Info.plist 的 `LSMultipleInstancesProhibited` 保证。
@main
@MainActor
enum Launcher {
    /// `NSApplication` 不持有委托，由这里保留。
    private static let delegate = AppDelegate()

    static func main() {
        NSApplication.shared.delegate = delegate
        NSApplication.shared.run()
    }
}
