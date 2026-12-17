// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
@testable import RemoteCore
import XCTest
@testable import AgentKit

final class StatsLogTests: XCTestCase {
    func testDeltasAddUpPerDayAndSession() throws {
        let state = FileManager.default.temporaryDirectory.appendingPathComponent("stats-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: state) }
        var delta = LinkStats()
        delta.countOut(100)
        delta.countOut(6 * 1024) // two billing units
        delta.connects = 1
        let log = StatsLog(stateDirectory: state, deviceID: "mac1", sessionID: "my-app")
        let day = Date(timeIntervalSince1970: 1_800_000_000)
        try log.add(delta, on: day)
        try log.add(delta, on: day)
        try StatsLog(stateDirectory: state, deviceID: "mac1", sessionID: "main").add(delta, on: day)

        let all = StatsLog.all(stateDirectory: state, deviceID: "mac1")
        XCTAssertEqual(all.map(\.session), ["main", "my-app"])
        let mine = try XCTUnwrap(all.first { $0.session == "my-app" }?.stats)
        XCTAssertEqual(mine.publishesOut, 4)
        XCTAssertEqual(mine.billedOut, 6)
        XCTAssertEqual(mine.bytesOut, 2 * (100 + 6 * 1024))
        XCTAssertEqual(mine.connects, 2)
        XCTAssertEqual(all.first?.day, StatsLog.day(day))
    }
}
#endif
