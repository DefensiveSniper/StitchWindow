import CoreGraphics
import Foundation
import StitchWindowCore
import XCTest

final class PreferencesTests: XCTestCase {
    private func decode(_ json: String) throws -> Preferences {
        try JSONDecoder().decode(Preferences.self, from: Data(json.utf8))
    }

    func testReadsExistingFileFormat() throws {
        // 已发给用户的版本写出的格式，键名不能改。
        let preferences = try decode("""
        {"theme":"dark","hosted_apps":[{"bundle_id":"a","path":"/a.app"}],"shared_window_size":[1275,887]}
        """)
        XCTAssertEqual(preferences.theme, .dark)
        XCTAssertEqual(preferences.windows[0].hostedApps, [HostedAppEntry(bundleID: "a", path: "/a.app")])
        XCTAssertEqual(preferences.windows[0].sharedWindowSize, CGSize(width: 1275, height: 887))
    }

    func testInvalidFieldsFallBackWithoutLosingTheRest() throws {
        XCTAssertEqual(try decode("{}"), Preferences())
        for size in ["[0,5]", "[5,-1]", "[5]", "null", "\"big\""] {
            let preferences = try decode("{\"theme\":\"sepia\",\"hosted_apps\":[{\"bundle_id\":\"a\",\"path\":\"/a.app\"}],\"shared_window_size\":\(size)}")
            XCTAssertEqual(preferences.theme, .system)
            XCTAssertEqual(preferences.windows[0].hostedApps.map(\.bundleID), ["a"])
            XCTAssertNil(preferences.windows[0].sharedWindowSize)
        }
    }

    func testFirstWindowKeepsTheKeysOlderVersionsRead() throws {
        var preferences = Preferences()
        preferences.windows = ["a", "b"].map { WindowEntry(hostedApps: [HostedAppEntry(bundleID: $0, path: "/\($0).app")], sharedWindowSize: CGSize(width: 900, height: 700)) }
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(preferences)) as? [String: Any])
        XCTAssertEqual((json["hosted_apps"] as? [[String: String]])?.map { $0["bundle_id"] }, ["a"])
        XCTAssertEqual(json["shared_window_size"] as? [Double], [900, 700])
        XCTAssertEqual((json["more_windows"] as? [Any])?.count, 1)

        // 只有一个窗口时，文件和原来一样。
        preferences.windows.removeLast()
        let single = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(preferences)) as? [String: Any])
        XCTAssertNil(single["more_windows"])
    }

    func testWindowNamesAreTidiedAndOmittedWhenEmpty() throws {
        let app = HostedAppEntry(bundleID: "a", path: "/a.app")
        XCTAssertEqual(WindowEntry(name: "  工作\n 沟通 ").name, "工作 沟通")
        XCTAssertEqual(WindowEntry(name: String(repeating: "长", count: 60)).name?.count, 40)
        for name in [nil, "", " \n "] {
            let entry = WindowEntry(hostedApps: [app], name: name)
            XCTAssertNil(entry.name)
            let json = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(entry)) as? [String: Any])
            XCTAssertEqual(Array(json.keys), ["hosted_apps"])
        }
        // 名称无效时不影响其他内容。
        for name in ["3", "null", "\" \""] {
            let window = try decode(#"{"hosted_apps":[{"bundle_id":"a","path":"/a.app"}],"window_name":\#(name)}"#).windows[0]
            XCTAssertNil(window.name)
            XCTAssertEqual(window.hostedApps, [app])
        }
    }

    func testDockNameIsAValidFileName() {
        XCTAssertNil(WindowEntry().dockName)
        XCTAssertEqual(WindowEntry(name: "通讯").dockName, "StitchWindow-通讯")
        XCTAssertEqual(WindowEntry(name: "A/B: C\u{0}").dockName, "StitchWindow-A:B： C")
        XCTAssertEqual(WindowEntry(name: "👩‍💻").dockName, "StitchWindow-👩‍💻")
        XCTAssertLessThanOrEqual(WindowEntry(name: String(repeating: "👨‍👩‍👧‍👦", count: 40)).dockName!.utf8.count, 240)
    }

    func testAnAppBelongsToOnlyOneWindow() throws {
        func windows(_ first: [String], _ others: [String]...) throws -> [[String]] {
            func list(_ ids: [String]) -> String {
                "[" + ids.map { #"{"bundle_id":"\#($0)","path":"/x.app"}"# }.joined(separator: ",") + "]"
            }
            let more = others.map { #"{"hosted_apps":\#(list($0))}"# }.joined(separator: ",")
            return try decode(#"{"hosted_apps":\#(list(first)),"more_windows":[\#(more)]}"#).windows.map { $0.hostedApps.map(\.bundleID) }
        }
        // 空窗口，包括去掉重复后变空的，不再恢复。
        XCTAssertEqual(try windows(["a"], ["a", "b"], ["b"], []), [["a"], ["b"]])
        XCTAssertEqual(try windows([], ["b"]), [["b"]])
        XCTAssertEqual(try windows([], []), [[]])
        XCTAssertEqual(try decode(#"{"more_windows":"bad"}"#).windows, [WindowEntry()])
    }

    func testFileRoundTripAndBackupOfDamagedFile() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = PreferencesFile(url: folder.appendingPathComponent("nested/preferences.json"))
        XCTAssertEqual(file.read(), Preferences())
        // 只读取不会留下文件，中途退出开场引导后下次还会出现。
        XCTAssertFalse(file.exists)

        var preferences = Preferences()
        preferences.theme = .light
        preferences.windows = [
            WindowEntry(hostedApps: [HostedAppEntry(bundleID: "b", path: "/b.app")], sharedWindowSize: CGSize(width: 900, height: 700), name: "工作"),
            WindowEntry(hostedApps: [HostedAppEntry(bundleID: "c", path: "/c.app")], name: "聊天 💬")
        ]
        try file.write(preferences)
        XCTAssertTrue(file.exists)
        XCTAssertEqual(file.read(), preferences)

        try Data("not json".utf8).write(to: file.url)
        XCTAssertEqual(file.read(), Preferences())
        XCTAssertEqual(try String(contentsOf: file.url.appendingPathExtension("broken"), encoding: .utf8), "not json")
    }
}
