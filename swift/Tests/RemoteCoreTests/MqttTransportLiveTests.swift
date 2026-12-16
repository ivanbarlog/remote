import XCTest
@testable import RemoteCore

/// Runs against a deployed authorizer. Skipped unless REMOTE_IOT_SPIKE_TOKEN is set.
/// Optional: REMOTE_IOT_SPIKE_HOST, REMOTE_IOT_SPIKE_AUTHORIZER, REMOTE_IOT_SPIKE_DEVICE.
final class MqttTransportLiveTests: XCTestCase {
    private struct Live {
        var host: String
        var authorizer: String
        var device: String
        var token: String
    }

    private func live() throws -> Live {
        let env = ProcessInfo.processInfo.environment
        guard let token = env["REMOTE_IOT_SPIKE_TOKEN"], !token.isEmpty else {
            throw XCTSkip("REMOTE_IOT_SPIKE_TOKEN not set")
        }
        return Live(
            host: env["REMOTE_IOT_SPIKE_HOST"] ?? "a14g35njrk5yfg-ats.iot.eu-central-1.amazonaws.com",
            authorizer: env["REMOTE_IOT_SPIKE_AUTHORIZER"] ?? "remote-spike-authorizer",
            device: env["REMOTE_IOT_SPIKE_DEVICE"] ?? "spike-device",
            token: token)
    }

    private func transport(_ live: Live, token: String? = nil) -> MqttTransport {
        MqttTransport(endpoint: MqttEndpoint(host: live.host, authorizer: live.authorizer, token: { token ?? live.token }))
    }

    private func suffix() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)) }

    private func eventually(_ message: String, timeout: TimeInterval = 15, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), message)
    }

    func testPublishAndReceiveThroughIoT() async throws {
        let live = try live()
        let client = transport(live)
        let received = Locked<[Data]>([])
        client.setOnMessage { _, payload in received.append(payload) }
        try await client.connect(clientID: "live-\(suffix())", keepAlive: 30)
        let topic = "remote/\(live.device)/live-\(suffix())/out"
        try await client.subscribe(topic)
        let payload = Data([0x02, 0x01, 0x00, 0xFF, 0x80])
        try await client.publish(topic, payload)
        await eventually("message echoed") { received.snapshot == [payload] }
        await client.disconnect()
    }

    func testBadTokenIsRefused() async throws {
        let live = try live()
        let client = transport(live, token: "wrong-token")
        do {
            try await client.connect(clientID: "live-\(suffix())", keepAlive: 30)
            XCTFail("bad token was accepted")
        } catch {
            // IoT closes the connection without a CONNACK.
        }
    }

    func testSessionLinkPairSurvivesReconnect() async throws {
        let live = try live()
        let session = "live-\(suffix())"
        func makeLink(_ role: LinkRole, _ client: MqttTransport) throws -> SessionLink {
            try SessionLink(SessionLinkConfig(
                transport: client, role: role, deviceID: live.device, sessionID: session,
                clientIDPrefix: role == .agent ? "agent" : "phone", ackEvery: 4, ackInterval: 0.2,
                session: { config in
                    var config = config
                    config.sleep = { _ in try await Task.sleep(nanoseconds: 200_000_000) }
                    return config
                }))
        }
        let agentTransport = transport(live)
        let phoneTransport = transport(live)
        let agent = try makeLink(.agent, agentTransport)
        let phone = try makeLink(.phone, phoneTransport)
        let phoneText = Locked<Data>(Data())
        phone.onData = { bytes in phoneText.update { $0.append(bytes) } }
        let agentTask = Task { await agent.run() }
        let phoneTask = Task { await phone.run() }
        await eventually("both connected") { agent.state == .connected && phone.state == .connected }

        await agent.send(Data("one ".utf8))
        await eventually("first delivered") { String(decoding: phoneText.snapshot, as: UTF8.self) == "one " }

        await phoneTransport.dropConnectionForTesting()
        await agent.send(Data("two ".utf8))
        await eventually("replayed after reconnect") { String(decoding: phoneText.snapshot, as: UTF8.self) == "one two " }
        XCTAssertEqual(agent.state, .connected)

        let big = String(repeating: "x", count: 300_000)
        await agent.send(Data(big.utf8))
        await eventually("chunked frame delivered") { phoneText.snapshot.count == "one two ".utf8.count + big.utf8.count }

        agentTask.cancel(); phoneTask.cancel()
        await agentTask.value; await phoneTask.value
    }
}

private final class Locked<T> {
    private let lock = NSLock()
    private var value: T
    init(_ value: T) { self.value = value }
    var snapshot: T { lock.lock(); defer { lock.unlock() }; return value }
    func update(_ body: (inout T) -> Void) { lock.lock(); body(&value); lock.unlock() }
}

private extension Locked where T == [Data] {
    func append(_ element: Data) { update { $0.append(element) } }
}
