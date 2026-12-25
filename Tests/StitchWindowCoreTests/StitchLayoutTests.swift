import CoreGraphics
import StitchWindowCore
import XCTest

final class StitchLayoutTests: XCTestCase {
    private let layout = StitchLayout(railWidth: 88, margin: 8)
    private let desktop = CGRect(x: 0, y: 30, width: 1600, height: 900)

    func testHostLeavesRoomForRailAndFrame() {
        let client = CGRect(x: 400, y: 200, width: 700, height: 500)
        let host = layout.host(around: client)
        XCTAssertEqual(host, CGRect(x: 312, y: 192, width: 796, height: 516))
        XCTAssertEqual(layout.client(in: host), client)
    }

    func testFitLeavesWindowsThatAlreadyFit() {
        let client = CGRect(x: 400, y: 200, width: 700, height: 500)
        XCTAssertEqual(layout.fit(client, in: desktop), client)
    }

    func testFitMovesBeforeResizing() {
        // 左边放不下侧栏、底边超出屏幕：只平移。
        let corner = CGRect(x: 10, y: 600, width: 700, height: 500)
        XCTAssertEqual(layout.fit(corner, in: desktop), CGRect(x: 88, y: 422, width: 700, height: 500))
        // 占满屏幕：只能缩小。
        XCTAssertEqual(layout.fit(desktop, in: desktop), CGRect(x: 88, y: 38, width: 1504, height: 884))
    }

    func testFitOnDisplayLeftOfAndAboveThePrimaryOne() {
        let display = CGRect(x: -1200, y: -700, width: 1200, height: 700)
        let client = CGRect(x: -1190, y: -690, width: 600, height: 400)
        XCTAssertEqual(layout.fit(client, in: display), CGRect(x: -1112, y: -690, width: 600, height: 400))
    }

    func testZoomIncludesRailAndRestoresOriginalFrame() {
        let start = CGRect(x: 350, y: 118, width: 1000, height: 710)
        var previous: CGRect?
        let zoomed = layout.toggleZoom(start, in: desktop, restoring: &previous)
        XCTAssertEqual(layout.host(around: zoomed), desktop)
        XCTAssertEqual(previous, start)
        XCTAssertEqual(layout.toggleZoom(zoomed, in: desktop, restoring: &previous), start)
        XCTAssertNil(previous)
    }

    func testZoomRestoresInsideCurrentDisplay() {
        let screen = CGRect(x: -1400, y: -280, width: 1400, height: 850)
        var previous: CGRect? = CGRect(x: 200, y: 80, width: 880, height: 680)
        let zoomed = layout.client(in: screen).offsetBy(dx: 1, dy: -1)
        let restored = layout.toggleZoom(zoomed, in: screen, restoring: &previous)
        XCTAssertTrue(screen.contains(layout.host(around: restored)))
        XCTAssertEqual(restored.size, CGSize(width: 880, height: 680))
        let initial = layout.toggleZoom(zoomed, in: screen, restoring: &previous)
        XCTAssertEqual(layout.host(around: initial), screen.insetBy(dx: 140, dy: 85))
    }
}

final class RectTests: XCTestCase {
    func testFlipMeasuresFromTheOtherEdgeAndUndoesItself() {
        let window = CGRect(x: 50, y: 100, width: 300, height: 200)
        let flipped = window.flipped(primaryHeight: 1000)
        XCTAssertEqual(flipped, CGRect(x: 50, y: 700, width: 300, height: 200))
        XCTAssertEqual(flipped.flipped(primaryHeight: 1000), window)
        // 主屏上方的显示器在从上往下量的坐标里是负数。
        XCTAssertEqual(CGRect(x: 0, y: 1000, width: 10, height: 500).flipped(primaryHeight: 1000).minY, -500)
    }

    func testMovedIntoAreaHandlesEachSideAndOversize() {
        let area = CGRect(x: 100, y: 100, width: 400, height: 300)
        let size = CGSize(width: 100, height: 50)
        func moved(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGRect(origin: CGPoint(x: x, y: y), size: size).moved(into: area).origin }
        XCTAssertEqual(moved(0, 0), CGPoint(x: 100, y: 100))
        XCTAssertEqual(moved(900, 900), CGPoint(x: 400, y: 350))
        XCTAssertEqual(moved(200, 200), CGPoint(x: 200, y: 200))
        let wide = CGRect(x: 0, y: 150, width: 999, height: 50)
        XCTAssertEqual(wide.moved(into: area), CGRect(x: 100, y: 150, width: 400, height: 50))
        XCTAssertEqual(wide.moved(into: .zero), wide)
    }

    func testCloseness() {
        let rect = CGRect(x: 10, y: 10, width: 100, height: 100)
        XCTAssertTrue(rect.isClose(to: rect.offsetBy(dx: 2, dy: -2), within: 2))
        XCTAssertFalse(rect.isClose(to: rect.offsetBy(dx: 3, dy: 0), within: 2))
        XCTAssertFalse(rect.isClose(to: rect.insetBy(dx: 0, dy: 3), within: 2))
    }
}
