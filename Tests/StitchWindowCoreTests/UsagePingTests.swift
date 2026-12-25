import Foundation
import StitchWindowCore
import XCTest

final class UsagePingTests: XCTestCase {
    func testIdentifierChangesEveryDay() {
        let noon = Date(timeIntervalSince1970: 1_798_200_000)
        let first = UsagePing.current(after: nil, now: noon)
        XCTAssertEqual(first.day, "2026-12-25")
        XCTAssertEqual(UsagePing.current(after: first, now: noon.addingTimeInterval(3600)), first)
        let next = UsagePing.current(after: first, now: noon.addingTimeInterval(86400))
        XCTAssertEqual(next.day, "2026-12-26")
        XCTAssertNotEqual(next.id, first.id)
        XCTAssertFalse(next.isSent)
    }

    func testBodyHasOnlyIdentifierAndVersion() throws {
        let ping = UsagePing.current(after: nil)
        let body = try JSONDecoder().decode([String: String].self, from: ping.body(version: XCTUnwrap(AppVersion("0.2"))))
        XCTAssertEqual(body, ["id": ping.id, "version": "0.2.0"])
    }
}
