import XCTest
@testable import RemoteCore

final class FakeBrokerTests: XCTestCase {
    func testPubSubWildcards() async throws {
        let b = FakeBroker()
        let pub = b.makeClient(), sub = b.makeClient()
        var got: [String] = []
        sub.setOnMessage { t, _ in got.append(t) }
        try await pub.connect(clientID: "p", keepAlive: 30)
        try await sub.connect(clientID: "s", keepAlive: 30)
        try await sub.subscribe("remote/+/s1/#")
        try await pub.publish("remote/mac1/s1/out", Data([1]))
        try await pub.publish("remote/mac1/s2/out", Data([1]))
        XCTAssertEqual(got, ["remote/mac1/s1/out"])
    }

    func testNotConnected() async {
        let c = FakeBroker().makeClient()
        do { try await c.publish("t", Data()); XCTFail() } catch { XCTAssertEqual(error as? TransportError, .notConnected) }
    }

    func testSameClientIDTakesOver() async throws {
        let b = FakeBroker()
        let a1 = b.makeClient(), a2 = b.makeClient()
        var lost = 0
        a1.setOnConnectionLost { _ in lost += 1 }
        try await a1.connect(clientID: "same", keepAlive: 30)
        try await a2.connect(clientID: "same", keepAlive: 30)
        XCTAssertEqual(lost, 1)
        XCTAssertFalse(a1.isConnected)
        XCTAssertTrue(a2.isConnected)
    }

    func testDropAndFailConnects() async throws {
        let b = FakeBroker()
        let c = b.makeClient()
        var lost = 0
        c.setOnConnectionLost { _ in lost += 1 }
        b.failNextConnects(1)
        do { try await c.connect(clientID: "x", keepAlive: 30); XCTFail() } catch { XCTAssertEqual(error as? TransportError, .connectFailed) }
        try await c.connect(clientID: "x", keepAlive: 30)
        b.drop(clientID: "x")
        XCTAssertEqual(lost, 1)
        XCTAssertFalse(c.isConnected)
    }
}
