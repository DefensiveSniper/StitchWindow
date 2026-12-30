import CoreGraphics
import Foundation
import StitchWindowCore
import XCTest

final class WindowLinkTests: XCTestCase {
    func testMessagesSurviveSplittingAndMerging() throws {
        let entry = WindowEntry(hostedApps: [HostedAppEntry(bundleID: "a", path: "/换行\n和\"引号\".app")], sharedWindowSize: CGSize(width: 900, height: 700), name: "工作 \"A\"")
        let release = try Release(data: Data(#"{"tag_name":"v0.2.0","body":"- 要点"}"#.utf8))
        let messages: [WindowCommand] = [
            .start(entry, waiting: true, origin: CGPoint(x: -10, y: 20), hidden: ["a"], parked: true), .start(WindowEntry(), waiting: false, origin: nil, hidden: [], parked: false),
            .update(theme: .dark, others: [WindowSummary(id: 2, title: "微信、QQ", apps: ["a", "b"])], release: PendingUpdate(release: release, percent: 40)),
            .update(theme: .light, others: [], release: nil),
            .show, .press(position: 3), .cycle(forward: true, throughWindows: false), .receive(path: "/b.app", hidden: true, opening: false), .handOver(id: "a"), .letGo(id: "a"), .retire
        ]
        let data = try messages.map(WindowLink.encode).reduce(Data(), +)
        for size in [1, 7, data.count] {
            var reader = WindowLink.Reader<WindowCommand>()
            var received: [WindowCommand] = []
            for start in stride(from: 0, to: data.count, by: size) {
                received += reader.read(data[start..<min(start + size, data.count)])
            }
            XCTAssertEqual(received, messages)
        }
    }

    func testDamagedLineDoesNotBlockTheNextOne() throws {
        var reader = WindowLink.Reader<WindowReport>()
        XCTAssertEqual(reader.read(Data("oops\n".utf8) + (try WindowLink.encode(WindowReport.quit))), [.quit])
    }
}
