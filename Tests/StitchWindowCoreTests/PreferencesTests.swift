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
        XCTAssertEqual(preferences.hostedApps, [HostedAppEntry(bundleID: "a", path: "/a.app")])
        XCTAssertEqual(preferences.sharedWindowSize, CGSize(width: 1275, height: 887))
    }

    func testInvalidFieldsFallBackWithoutLosingTheRest() throws {
        XCTAssertEqual(try decode("{}"), Preferences())
        for size in ["[0,5]", "[5,-1]", "[5]", "null", "\"big\""] {
            let preferences = try decode("{\"theme\":\"sepia\",\"hosted_apps\":[{\"bundle_id\":\"a\",\"path\":\"/a.app\"}],\"shared_window_size\":\(size)}")
            XCTAssertEqual(preferences.theme, .system)
            XCTAssertEqual(preferences.hostedApps.map(\.bundleID), ["a"])
            XCTAssertNil(preferences.sharedWindowSize)
        }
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
        preferences.hostedApps = [HostedAppEntry(bundleID: "b", path: "/b.app")]
        preferences.sharedWindowSize = CGSize(width: 900, height: 700)
        try file.write(preferences)
        XCTAssertTrue(file.exists)
        XCTAssertEqual(file.read(), preferences)

        try Data("not json".utf8).write(to: file.url)
        XCTAssertEqual(file.read(), Preferences())
        XCTAssertEqual(try String(contentsOf: file.url.appendingPathExtension("broken"), encoding: .utf8), "not json")
    }
}
