import XCTest
@testable import MqttSpike

/// Live tests against the deployed spike authorizer. Skipped unless REMOTE_IOT_SPIKE_TOKEN is set.
final class LiveSpikeTests: XCTestCase {
    private func config() throws -> SpikeConfig {
        try XCTSkipUnless(SpikeConfig.fromEnvironment() != nil, "REMOTE_IOT_SPIKE_TOKEN not set")
        return SpikeConfig.fromEnvironment()!
    }

    func testMQTTNIOTcpALPN() async throws {
        let cfg = try config()
        _ = try await runMQTTNIO(cfg, transport: .tcpALPN)
        let refused = await mqttNIORefuses(cfg, transport: .tcpALPN, token: "wrong")
        XCTAssertTrue(refused)
    }

    func testMQTTNIOWebSocket() async throws {
        let cfg = try config()
        _ = try await runMQTTNIO(cfg, transport: .webSocket)
        let refused = await mqttNIORefuses(cfg, transport: .webSocket, token: "wrong")
        XCTAssertTrue(refused)
    }

    func testURLSessionWebSocket() async throws {
        #if !canImport(Network)
        throw XCTSkip("URLSessionWebSocketTask is unsupported by swift-corelibs-foundation (libcurl)")
        #endif
        let cfg = try config()
        let code = try await runURLSessionWebSocket(cfg)
        XCTAssertEqual(code, 0)
    }
}

final class RawMQTTTests: XCTestCase {
    func testConnectPacketLayout() {
        let p = [UInt8](RawMQTT.connectPacket(clientID: "c", username: "u", password: "p"))
        XCTAssertEqual(p[0], 0x10)
        XCTAssertEqual(Int(p[1]), p.count - 2)
        XCTAssertEqual(p[9], 0xC2)  // user, password, clean session
    }

    func testConnack() {
        XCTAssertEqual(RawMQTT.connackReturnCode(Data([0x20, 0x02, 0x00, 0x05])), 5)
        XCTAssertNil(RawMQTT.connackReturnCode(Data([0x30, 0x02, 0x00, 0x00])))
    }
}
