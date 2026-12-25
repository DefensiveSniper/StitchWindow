import StitchWindowCore
import XCTest

final class LatestFrameTests: XCTestCase {
    func testBusyConsumerOnlySchedulesTheLatestPosition() {
        let frames = LatestFrame<CGPoint>()
        XCTAssertNil(frames.take())
        XCTAssertTrue(frames.offer(.zero))
        for x in 1...500 {
            XCTAssertFalse(frames.offer(CGPoint(x: x, y: -x)))
        }
        XCTAssertEqual(frames.take(), CGPoint(x: 500, y: -500))
        XCTAssertNil(frames.take())
        XCTAssertTrue(frames.offer(.zero))
        XCTAssertEqual(frames.take(), .zero)
    }

    func testConcurrentOffersScheduleOneReadAndPreserveRelease() {
        let frames = LatestFrame<Int>()
        let scheduled = expectation(description: "只安排一次读取")
        scheduled.assertForOverFulfill = true
        DispatchQueue.concurrentPerform(iterations: 100) { index in
            if frames.offer(index) { scheduled.fulfill() }
        }
        wait(for: [scheduled], timeout: 1)
        XCTAssertFalse(frames.offer(100))
        XCTAssertEqual(frames.take(), 100)
    }
}
