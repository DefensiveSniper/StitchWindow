import AppKit

/// 程序入口。`LSMultipleInstancesProhibited` 保证用户只能打开一个，其他窗口的进程由它直接启动。
@main
@MainActor
enum Launcher {
    /// `NSApplication` 不持有委托，由这里保留。
    private static let delegate: NSObject & NSApplicationDelegate =
        CommandLine.arguments.contains(WindowProcess.argument) ? WindowDelegate() : AppDelegate()

    static func main() {
        NSApplication.shared.delegate = delegate
        NSApplication.shared.run()
    }
}
