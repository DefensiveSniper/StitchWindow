import Foundation
import StitchWindowCore
import XCTest

final class ReleaseTests: XCTestCase {
    func testComparesVersionsByNumber() throws {
        func version(_ text: String) throws -> AppVersion { try XCTUnwrap(AppVersion(text)) }
        XCTAssertLessThan(try version("0.1.9"), try version("v0.1.10"))
        XCTAssertLessThan(try version("0.9.9"), try version("1.0"))
        XCTAssertEqual(try version("v1.2"), try version("1.2.0"))
        XCTAssertEqual(try version("v1.2").description, "1.2.0")
        for text in ["", "v", "1.x", "1..2", "1.0-beta", "-1.0"] { XCTAssertNil(AppVersion(text), text) }
    }

    func testReadsReleaseAndIgnoresReturnedAddress() throws {
        let release = try Release(data: Data(#"{"tag_name":"v0.2.0","html_url":"https://example.com/"}"#.utf8))
        XCTAssertEqual(release.version, AppVersion("0.2.0"))
        XCTAssertEqual(release.archive.absoluteString, "https://github.com/DefensiveSniper/StitchWindow/releases/download/v0.2.0/StitchWindow.zip")
        for body in [#"{"tag_name":"../evil"}"#, "{}", "not json"] {
            XCTAssertThrowsError(try Release(data: Data(body.utf8)))
        }
    }

    func testReadsHighlightsFromNotes() throws {
        let body = "## 拖动窗口\\n\\n- 拖动**窗口**时更快。\\n* 见[文档](https://a.b/c)和 `代码`。\\n\\n1. 不算\\n- 三\\n- 四\\n- 五"
        let release = try Release(data: Data("{\"tag_name\":\"v1.0.0\",\"body\":\"\(body)\"}".utf8))
        XCTAssertEqual(release.highlights, ["拖动窗口时更快", "见文档和 代码", "三", "四"])
        XCTAssertEqual(try Release(data: Data(#"{"tag_name":"v1.0.0","body":null}"#.utf8)).highlights, [])
    }

    func testUpdatePreferencesAreOptional() throws {
        XCTAssertTrue(try JSONDecoder().decode(Preferences.self, from: Data("{}".utf8)).checksForUpdates)
        var preferences = Preferences()
        preferences.checksForUpdates = false
        XCTAssertEqual(try JSONDecoder().decode(Preferences.self, from: JSONEncoder().encode(preferences)), preferences)
    }
}
