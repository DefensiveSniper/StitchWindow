import StitchWindowCore
import XCTest

final class HostedAppTests: XCTestCase {
    func testDockBadgeCounts() {
        for value in ["1", "27", "99+", "1280", "１２"] {
            XCTAssertEqual(HostedApp.badgeCount(" \(value)\n"), value)
        }
        for value in [nil, "", "0", "00", "+", "•", "50%", "正在下载"] {
            XCTAssertNil(HostedApp.badgeCount(value))
        }
    }

    func testMoveClampsToBounds() {
        var apps = [app("a"), app("b"), app("c")]
        apps.move(id: "a", to: 1)
        XCTAssertEqual(apps.map(\.id), ["b", "a", "c"])
        apps.move(id: "b", to: 99)
        XCTAssertEqual(apps.map(\.id), ["a", "c", "b"])
        apps.move(id: "b", to: -1)
        XCTAssertEqual(apps.map(\.id), ["b", "a", "c"])
        apps.move(id: "missing", to: 0)
        XCTAssertEqual(apps.map(\.id), ["b", "a", "c"])
    }

    /// 系统给出的顺序随前后层级变化，轮换要能走遍每一扇再回到开头。
    func testWindowsRotateInStableOrder() {
        var item = app("a")
        XCTAssertNil(item.nextWindow)
        item.windows = [HostedWindow(id: 30, title: "三")]
        item.currentWindow = 30
        XCTAssertNil(item.nextWindow)
        var visited: [Int] = []
        for _ in 0..<4 {
            // 当前窗口总在系统列表最前。
            let current = item.currentWindow!
            item.windows = ([current] + [30, 20, 10].filter { $0 != current }).map { HostedWindow(id: $0, title: "") }
            item.currentWindow = item.nextWindow
            visited.append(item.currentWindow!)
        }
        XCTAssertEqual(visited, [10, 20, 30, 10])
        XCTAssertEqual(item.windows.map(\.id), [10, 20, 30])
        item.currentWindow = 99
        XCTAssertEqual(item.nextWindow, 10)
    }

    private func app(_ id: String) -> HostedApp {
        HostedApp(entry: HostedAppEntry(bundleID: id, path: "/\(id).app"), name: id)
    }
}
