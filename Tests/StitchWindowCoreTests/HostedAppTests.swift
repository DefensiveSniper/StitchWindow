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

    func testCycleStopsOncePerAppOrAtEveryWindow() {
        var apps = [app("a"), app("b"), app("c"), app("d")]
        apps[2].windows = [3, 1, 2].map { HostedWindow(id: $0, title: "") }
        apps[2].currentWindow = 2
        func walk(_ start: CycleStop, _ forward: Bool, _ throughWindows: Bool, _ count: Int) -> [String] {
            var stop = start
            return (0..<count).map { _ in
                // b 没有打开窗口。
                stop = apps.stop(after: stop, forward: forward, throughWindows: throughWindows) { $0.id != "b" }!
                return stop.app + (stop.window.map(String.init) ?? "")
            }
        }
        XCTAssertEqual(walk(CycleStop(app: "a"), true, false, 4), ["c", "d", "a", "c"])
        XCTAssertEqual(walk(CycleStop(app: "a"), false, false, 3), ["d", "c", "a"])
        XCTAssertEqual(walk(CycleStop(app: "a"), true, true, 6), ["c1", "c2", "c3", "d", "a", "c1"])
        XCTAssertEqual(walk(CycleStop(app: "a"), false, true, 5), ["d", "c3", "c2", "c1", "a"])
        // 没有指明窗口时，从应用当前的那一扇接着走。
        XCTAssertEqual(walk(CycleStop(app: "c"), true, true, 1), ["c3"])
        // 当前应用的窗口刚关掉，仍从它的位置出发。
        XCTAssertEqual(walk(CycleStop(app: "b"), true, false, 1), ["c"])
        XCTAssertEqual(walk(CycleStop(app: "b"), false, false, 1), ["a"])
        XCTAssertEqual(walk(CycleStop(app: ""), true, false, 1), ["a"])
        XCTAssertEqual(walk(CycleStop(app: ""), false, false, 1), ["d"])
        XCTAssertNil(apps.stop(after: CycleStop(app: "a"), forward: true, throughWindows: true) { $0.id == "a" })
    }

    private func app(_ id: String) -> HostedApp {
        HostedApp(entry: HostedAppEntry(bundleID: id, path: "/\(id).app"), name: id)
    }
}
