import CoreGraphics
import StitchWindowCore
import XCTest

final class DropLandingTests: XCTestCase {
    private func landing(_ count: Int, viewport: CGFloat = 400, offset: CGFloat = 0) -> DropLanding {
        DropLanding(count: count, rowHeight: 60, lead: 15, viewport: viewport, offset: offset)
    }

    func testFollowsThePointerWithoutScrollingWhenEverythingFits() {
        var landing = landing(3)
        for (y, index) in [(CGFloat(20), 0), (80, 1), (150, 2), (210, 3), (390, 3), (-60, 0)] {
            landing.move(to: y)
            XCTAssertEqual(landing.index, index)
            XCTAssertEqual(landing.offset, 0)
        }
    }

    func testScrollsOnlyFarEnoughToRevealTheSlot() {
        var landing = landing(12)
        landing.move(to: 350)
        XCTAssertEqual(landing.index, 5)
        XCTAssertEqual(landing.offset, 0)
        // 第 7 格从 375 开始，只露出一截。
        landing.move(to: 390)
        XCTAssertEqual(landing.index, 6)
        XCTAssertEqual(landing.offset, 375 + 60 + 24 - 400)
    }

    func testHoldingStillDoesNotKeepScrolling() {
        var landing = landing(12)
        landing.move(to: 390)
        let settled = (landing.index, landing.offset)
        for jitter in [391, 388, 395, 390] as [CGFloat] {
            landing.move(to: jitter)
            XCTAssertEqual(landing.index, settled.0)
            XCTAssertEqual(landing.offset, settled.1)
        }
    }

    func testMovingBackNeverGoesFurtherInTheScrolledDirection() {
        var landing = landing(12)
        landing.move(to: 390)
        var last = landing.index
        for y in stride(from: CGFloat(385), through: 20, by: -5) {
            landing.move(to: y)
            XCTAssertLessThanOrEqual(landing.index, last)
            last = landing.index
        }
        XCTAssertLessThan(last, 3)
        // 继续往前移则一格一格露出后面的位置。
        landing.move(to: 390)
        let index = landing.index
        landing.move(to: 405)
        XCTAssertEqual(landing.index, index + 1)
    }

    func testMovingBackUpDoesNotScrollWhileTheSlotIsVisible() {
        var landing = landing(12)
        landing.move(to: 390)
        let offset = landing.offset
        landing.move(to: 200)
        XCTAssertEqual(landing.index, 4)
        XCTAssertEqual(landing.offset, offset)
    }

    func testEdgesReachBothEnds() {
        var landing = landing(12)
        landing.move(to: 440)
        XCTAssertEqual(landing.index, 12)
        XCTAssertEqual(landing.offset, 15 + 13 * 60 + 24 - 400)
        landing.move(to: -40)
        XCTAssertEqual(landing.index, 0)
        XCTAssertEqual(landing.offset, 0)
    }
}
