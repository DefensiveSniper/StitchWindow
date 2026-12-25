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

    private func app(_ id: String) -> HostedApp {
        HostedApp(entry: HostedAppEntry(bundleID: id, path: "/\(id).app"), name: id)
    }
}
