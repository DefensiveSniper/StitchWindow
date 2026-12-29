import CoreGraphics
import Foundation
import StitchWindowCore
import XCTest

final class FocusLayoutTests: XCTestCase {
    private let area = CGRect(x: 100, y: 50, width: 1212, height: 812)
    private let right = CGPoint(x: 1200, y: 700)

    private func dropping(_ id: String, _ point: CGPoint, on layout: FocusLayout) throws -> FocusLayout {
        try XCTUnwrap(layout.drop(id, at: point, in: area)).layout
    }

    /// 主应用在左，右边上下两块。
    private func three() throws -> FocusLayout {
        try dropping("c", right, on: dropping("b", right, on: FocusLayout("a")))
    }

    func testDropsBuildUpToFour() throws {
        let one = FocusLayout("a")
        XCTAssertEqual(one.frames(in: area), ["a": area])
        XCTAssertEqual(try dropping("b", CGPoint(x: 120, y: 400), on: one).columns, [["b"], ["a"]])

        let layout = try three()
        XCTAssertEqual(layout.columns, [["a"], ["b", "c"]])
        let frames = layout.frames(in: area)
        XCTAssertEqual(frames["a"], CGRect(x: 100, y: 50, width: 600, height: 812))
        XCTAssertEqual(frames["b"], CGRect(x: 712, y: 50, width: 600, height: 400))
        XCTAssertEqual(frames["c"], CGRect(x: 712, y: 462, width: 600, height: 400))

        let four = try dropping("d", CGPoint(x: 200, y: 100), on: layout)
        XCTAssertEqual(four.columns, [["d", "a"], ["b", "c"]])
        // 已经四个时，落在哪块就换掉哪块。
        let drop = try XCTUnwrap(four.drop("e", at: right, in: area))
        XCTAssertEqual(drop.kind, .replace)
        XCTAssertEqual(drop.layout.columns, [["d", "a"], ["b", "e"]])
    }

    func testDroppingAPaneSwapsAndIgnoresItself() throws {
        let layout = try three()
        XCTAssertEqual(try dropping("a", right, on: layout).columns, [["c"], ["b", "a"]])
        XCTAssertNil(layout.drop("c", at: right, in: area))
        XCTAssertNil(FocusLayout("a").drop("a", at: right, in: area))
        XCTAssertNil(layout.drop("d", at: .zero, in: area))
    }

    func testRemovingKeepsTwoColumns() throws {
        var layout = try three()
        layout.remove("a")
        XCTAssertEqual(layout.columns, [["b"], ["c"]])
        layout.remove("b")
        XCTAssertFalse(layout.isShared)
        XCTAssertEqual(layout.ids, ["c"])
        layout.remove("c")
        XCTAssertEqual(layout.ids, ["c"])
    }

    func testMinimumSizesTakeRoomFromTheOtherSide() throws {
        let layout = try three(), minimums = ["c": CGSize(width: 700, height: 470)]
        let frames = layout.frames(in: area, minimums: minimums)
        XCTAssertEqual(frames["a"]?.width, 500)
        XCTAssertEqual(frames["b"]?.size, CGSize(width: 700, height: 330))
        XCTAssertEqual(frames["c"]?.size, CGSize(width: 700, height: 470))
        XCTAssertEqual(layout.minimum(minimums), CGSize(width: 712, height: 482))
        XCTAssertEqual(layout.smallest(minimums), CGSize(width: 1192, height: 802))
    }

    func testFloorGivesWayOnSmallScreens() throws {
        let small = CGRect(x: 0, y: 0, width: 812, height: 612)
        let frames = try three().frames(in: small)
        XCTAssertEqual(frames["a"]?.width, 400)
        XCTAssertEqual(frames["c"], CGRect(x: 412, y: 312, width: 400, height: 300))
    }

    func testMovingSeams() throws {
        var layout = try three()
        layout.move(.split, to: CGPoint(x: 656, y: 0), in: area)
        XCTAssertEqual(layout.frames(in: area)["a"]?.width, 550)
        layout.move(.split, to: .zero, in: area)
        XCTAssertEqual(layout.frames(in: area)["a"]?.width, FocusLayout.floor.width)
        layout.move(.across(1), to: CGPoint(x: 0, y: 406), in: area)
        XCTAssertEqual(layout.frames(in: area)["b"]?.height, 350)
        XCTAssertEqual(Set(layout.seams(in: area).keys), [.split, .across(1)])
        XCTAssertEqual(layout.seams(in: area)[.across(1)]?.minY, 400)
    }

    func testResizingAPaneMovesOuterEdgeAndSeam() throws {
        var layout = try three()
        // 右下角这块向外拉大 50，左边界向左推 100。
        let next = layout.adopt(CGRect(x: 612, y: 462, width: 750, height: 450), for: "c", in: area)
        XCTAssertEqual(next, CGRect(x: 100, y: 50, width: 1262, height: 862))
        let frames = layout.frames(in: next)
        XCTAssertEqual(frames["c"], CGRect(x: 612, y: 462, width: 750, height: 450))
        XCTAssertEqual(frames["a"]?.maxX, 600)
    }

    func testGripsCoverSeamsAndOuterEdges() throws {
        let layout = try three()
        func grip(_ x: CGFloat, _ y: CGFloat) -> FocusLayout.Grip? { layout.grip(at: CGPoint(x: x, y: y), in: area) }
        // 缝在 700 到 712 之间，两侧应用的边框也算。
        for x: CGFloat in [696, 706, 716] { XCTAssertEqual(grip(x, 200)?.split, true) }
        XCTAssertNil(grip(690, 200))
        XCTAssertEqual(grip(1000, 447)?.across, 1)
        XCTAssertNil(grip(300, 456))
        let crossing = try XCTUnwrap(grip(710, 456))
        XCTAssertTrue(crossing.split && crossing.across == 1)
        let edge = try XCTUnwrap(grip(1310, 300)), corner = try XCTUnwrap(grip(1310, 855))
        XCTAssertTrue(edge.right && !edge.bottom && !edge.top)
        XCTAssertTrue(corner.right && corner.bottom)
        XCTAssertNil(grip(1320, 300))
        // 应用自己的拐角比边框更容易按到，靠里一点也要接管。
        let inner = try XCTUnwrap(grip(691, 853))
        XCTAssertTrue(inner.split && inner.bottom && inner.across == nil)
    }

    func testPullingKeepsLimits() throws {
        let layout = try three(), limit = CGRect(x: 0, y: 0, width: 1400, height: 900)
        var split = FocusLayout.Grip()
        split.split = true
        let moved = layout.pulled(split, by: CGVector(dx: -60, dy: 0), in: area, limit: limit)
        XCTAssertEqual(moved.area, area)
        XCTAssertEqual(moved.layout.frames(in: area)["a"]?.width, 540)
        XCTAssertEqual(layout.pulled(split, by: CGVector(dx: -900, dy: 0), in: area, limit: limit).layout.frames(in: area)["a"]?.width, 480)
        var corner = FocusLayout.Grip()
        corner.right = true
        corner.bottom = true
        XCTAssertEqual(layout.pulled(corner, by: CGVector(dx: 300, dy: 10), in: area, limit: limit).area, CGRect(x: 100, y: 50, width: 1300, height: 822))
        XCTAssertEqual(
            layout.pulled(corner, by: CGVector(dx: -900, dy: -900), in: area, limit: limit).area.size, CGSize(width: 972, height: 652)
        )
    }

    func testCodingRejectsBrokenLayouts() throws {
        let layout = try three()
        XCTAssertEqual(try JSONDecoder().decode(FocusLayout.self, from: JSONEncoder().encode(layout)), layout)
        for json in [
            #"{"columns":[["a"]],"split":0.5,"across":[0.5,0.5]}"#, #"{"columns":[["a"],["a"]],"split":0.5,"across":[0.5,0.5]}"#,
            #"{"columns":[["a"],[]],"split":0.5,"across":[0.5,0.5]}"#, #"{"columns":[["a"],["b"]],"split":1.5,"across":[0.5,0.5]}"#
        ] { XCTAssertThrowsError(try JSONDecoder().decode(FocusLayout.self, from: Data(json.utf8))) }
    }
}
