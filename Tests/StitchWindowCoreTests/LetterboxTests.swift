import CoreGraphics
import StitchWindowCore
import XCTest

final class LetterboxTests: XCTestCase {
    private let area = CGRect(x: 455, y: 162, width: 1090, height: 806)

    func testPortraitLeavesSidesAndLandscapeLeavesTopAndBottom() {
        let portrait = Letterbox.centered(Letterbox.scaled(CGSize(width: 9, height: 16), toFit: area.size), in: area)
        XCTAssertEqual(portrait, CGRect(x: 773, y: 162, width: 453, height: 806))
        let landscape = Letterbox.centered(Letterbox.scaled(CGSize(width: 1600, height: 900), toFit: area.size), in: area)
        XCTAssertEqual(landscape, CGRect(x: 455, y: 258, width: 1090, height: 613))
    }

    func testAreaUndoesCentering() {
        for size in [CGSize(width: 453, height: 805), CGSize(width: 1090, height: 613), CGSize(width: 400, height: 401)] {
            XCTAssertEqual(Letterbox.area(area.size, around: Letterbox.centered(size, in: area)), area)
        }
    }

    func testOnlyClearlySmallerWindowsAreBoxed() {
        XCTAssertTrue(Letterbox.isNeeded(CGSize(width: 453, height: 805), in: area.size))
        // 终端按字符格取整，差几点时底板贴合它。
        XCTAssertFalse(Letterbox.isNeeded(CGSize(width: 1084, height: 790), in: area.size))
        // 最小尺寸比内容区大的窗口放不进来。
        XCTAssertFalse(Letterbox.isNeeded(CGSize(width: 453, height: 900), in: area.size))
    }

    func testRatioToleratesRounding() {
        XCTAssertTrue(Letterbox.hasSameRatio(CGSize(width: 453, height: 805), CGSize(width: 509, height: 905)))
        XCTAssertFalse(Letterbox.hasSameRatio(CGSize(width: 453, height: 805), CGSize(width: 805, height: 453)))
    }

    func testAreaFollowsMovesAndUserResizesButNotTheAppItself() {
        let window = Letterbox.centered(CGSize(width: 453, height: 805), in: area)
        func follow(_ new: CGRect, byUser: Bool) -> CGRect { Letterbox.follow(area, from: window, to: new, resizedByUser: byUser) }
        XCTAssertEqual(follow(window.offsetBy(dx: 30, dy: -20), byUser: false), area.offsetBy(dx: 30, dy: -20))
        // 从左上角拖大，右边和下边不动。
        let dragged = CGRect(x: window.minX - 45, y: window.minY - 80, width: 498, height: 885)
        XCTAssertEqual(follow(dragged, byUser: true), CGRect(x: 410, y: 82, width: 1135, height: 886))
        XCTAssertEqual(follow(CGRect(x: 500, y: 200, width: 805, height: 453), byUser: false), area)
    }
}
