import StitchWindowCore
import XCTest

final class WindowDragTests: XCTestCase {
    private let start = CGRect(x: 1170, y: 185, width: 560, height: 470)
    private let press = CGPoint(x: 1450, y: 200)
    private let pointer = CGPoint(x: 860, y: 464)

    func testWindowCanTrailThePointer() {
        let current = start.offsetBy(dx: -516, dy: 230)
        XCTAssertTrue(WindowDrag.moved(from: start, to: current, pointer: pointer, pressed: press))
    }

    func testStationaryResizeAndUnrelatedMovementDoNotImport() {
        for frame in [start, start.offsetBy(dx: -2, dy: 1), start.offsetBy(dx: 80, dy: 5), start.insetBy(dx: -50, dy: 30)] {
            XCTAssertFalse(WindowDrag.moved(from: start, to: frame, pointer: pointer, pressed: press))
        }
    }

    func testDesktopDropKeepsTitleVisibleOnEitherDisplay() {
        let area = CGRect(x: -1500, y: 35, width: 1500, height: 900)
        for (point, expected) in [(CGPoint(x: -920, y: 200), CGPoint(x: -1200, y: 180)),
                                  (CGPoint(x: -1500, y: 4), CGPoint(x: -1500, y: 35)),
                                  (CGPoint(x: -20, y: 924), CGPoint(x: -560, y: 465))] {
            XCTAssertEqual(WindowDrag.desktopOrigin(at: point, size: start.size, visible: area), expected)
        }
    }
}
