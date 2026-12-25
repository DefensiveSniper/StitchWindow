import StitchWindowCore
import XCTest

final class DragReorderTests: XCTestCase {
    private let drag = DragReorder(source: 1, count: 5)

    func testHorizontalDropRequiresClearingTheRail() {
        for x in [-16, 0, 30, 60, 76] {
            XCTAssertFalse(DragReorder.detaches(pointerX: CGFloat(x), railWidth: 60))
        }
        XCTAssertTrue(DragReorder.detaches(pointerX: -17, railWidth: 60))
        XCTAssertTrue(DragReorder.detaches(pointerX: 77, railWidth: 60))
    }

    func testDestinationRoundsAndStaysInList() {
        XCTAssertEqual(drag.destination(travel: 0.4), 1)
        XCTAssertEqual(drag.destination(travel: 0.6), 2)
        XCTAssertEqual(drag.destination(travel: -9), 0)
        XCTAssertEqual(drag.destination(travel: 9), 4)
    }

    func testRemovingClosesGapIncludingAddButton() {
        for index in [0, 2, 3, 4, 5] {
            let position = drag.position(of: index, travel: 2, detaching: true)
            XCTAssertEqual(position, CGFloat(index == 0 ? 0 : index - 1))
        }
        XCTAssertEqual(drag.position(of: 1, travel: 0), 1)
    }

    func testNeighboursArePushedAwayAndNearerOnesMore() {
        let shifts = (2...4).map { drag.position(of: $0, travel: 0) - CGFloat($0) }
        XCTAssertGreaterThan(shifts[2], 0)
        XCTAssertGreaterThan(shifts[1], shifts[2])
        XCTAssertGreaterThan(shifts[0], shifts[1])
        XCTAssertLessThan(drag.position(of: 0, travel: 0), 0)
    }

    func testPassedItemsTakeTheFreedSlot() {
        // 向下拖两格：2、3 各上移一格，4 与 0 留在原处附近。
        for (index, slot) in [(2, 1), (3, 2), (4, 4), (0, 0)] {
            XCTAssertEqual(drag.position(of: index, travel: 2), CGFloat(slot), accuracy: 0.2)
        }
        // 向上拖一格：0 下移一格。
        XCTAssertEqual(drag.position(of: 0, travel: -1), 1, accuracy: 0.2)
    }

    func testTrailingContentIsPushedButNeverPassed() {
        XCTAssertEqual(drag.position(of: 5, travel: 3), 5, accuracy: 0.2)
        XCTAssertGreaterThan(drag.position(of: 5, travel: 3), 5)
    }

    func testMotionIsContinuousInBothDirections() {
        for index in 0...5 where index != drag.source {
            var last = drag.position(of: index, travel: -1)
            for travel in stride(from: CGFloat(-1), through: 3, by: 0.01) {
                let next = drag.position(of: index, travel: travel)
                XCTAssertLessThan(abs(next - last), 0.07, "index \(index) travel \(travel)")
                last = next
            }
        }
    }

    func testSpringSettlesAndCanBeRedirected() {
        var spring = Spring(position: 0)
        for _ in 0..<10 { spring.advance(to: 60, by: 1.0 / 60) }
        XCTAssertGreaterThan(spring.position, 0)
        for _ in 0..<90 { spring.advance(to: -20, by: 1.0 / 60) }
        XCTAssertTrue(spring.isResting(at: -20))
        spring.advance(to: 1000, by: 10)
        XCTAssertLessThan(spring.position, 1500)
    }
}
