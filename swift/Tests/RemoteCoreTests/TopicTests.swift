import XCTest
@testable import RemoteCore

final class TopicTests: XCTestCase {
    func testParse() throws {
        let (g, c) = try Topic.parse(scope: "remote", topic: "remote/mac1/s1/out")
        XCTAssertEqual(g, "mac1")
        XCTAssertEqual(c, "s1/out")
        XCTAssertThrowsError(try Topic.parse(scope: "remote", topic: "other/mac1/s1"))
        XCTAssertThrowsError(try Topic.parse(scope: "remote", topic: "remote/mac1"))
        XCTAssertThrowsError(try Topic.parse(scope: "remote", topic: "remote/mac 1/x"))
    }

    func testLimits() {
        let long = String(repeating: "a", count: 128)
        XCTAssertThrowsError(try Topic.build(scope: long, group: long, channel: "x")) { XCTAssertEqual($0 as? Topic.Failure, .tooLong) }
        XCTAssertFalse(Topic.isSafeID(String(repeating: "a", count: 129)))
        XCTAssertFalse(Topic.isSafeID(""))
    }

    func testSessionChannel() throws {
        XCTAssertEqual(try Topic.sessionChannel(sessionID: "s1", name: "out"), "s1/out")
        XCTAssertThrowsError(try Topic.sessionChannel(sessionID: "s/1", name: "out"))
    }
}
