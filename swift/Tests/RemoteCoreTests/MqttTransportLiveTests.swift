import XCTest
@testable import RemoteCore

/// Runs against the deployed stack. Skipped unless REMOTE_LIVE_AGENT_TOKEN and REMOTE_LIVE_PHONE_TOKEN are set.
/// Optional: REMOTE_LIVE_HOST, REMOTE_LIVE_AUTHORIZER, REMOTE_LIVE_DEVICE (default mac1).
/// Client ids must be `<role>-<device>-...` and the agent token may only publish on `out`.
final class MqttTransportLiveTests: XCTestCase {
    private struct Live {
        var host: String
        var authorizer: String
        var device: String
        var agentToken: String
        var phoneToken: String
    }

    private func live() throws -> Live {
        let env = ProcessInfo.processInfo.environment
        guard let agentToken = env["REMOTE_LIVE_AGENT_TOKEN"], !agentToken.isEmpty,
              let phoneToken = env["REMOTE_LIVE_PHONE_TOKEN"], !phoneToken.isEmpty else {
            throw XCTSkip("REMOTE_LIVE_AGENT_TOKEN and REMOTE_LIVE_PHONE_TOKEN not set")
        }
        return Live(
            host: env["REMOTE_LIVE_HOST"] ?? "a14g35njrk5yfg-ats.iot.eu-central-1.amazonaws.com",
            authorizer: env["REMOTE_LIVE_AUTHORIZER"] ?? "remote-authorizer",
            device: env["REMOTE_LIVE_DEVICE"] ?? "mac1",
            agentToken: agentToken, phoneToken: phoneToken)
    }

    private func transport(_ live: Live, token: String) -> MqttTransport {
        MqttTransport(endpoint: MqttEndpoint(host: live.host, authorizer: live.authorizer, token: { token }))
    }

    private func suffix() -> String { String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)) }

    private func eventually(_ message: String, timeout: TimeInterval = 15, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertTrue(condition(), message)
    }

    func testAgentAndPhoneExchangeFramesOnTheirOwnTopics() async throws {
        let live = try live()
        let session = "live-\(suffix())"
        let agent = transport(live, token: live.agentToken)
        let phone = transport(live, token: live.phoneToken)
        let atPhone = Locked<[Data]>([])
        let atAgent = Locked<[Data]>([])
        phone.setOnMessage { _, payload in atPhone.append(payload) }
        agent.setOnMessage { _, payload in atAgent.append(payload) }
        try await agent.connect(clientID: "agent-\(live.device)-\(suffix())", keepAlive: 30)
        try await phone.connect(clientID: "phone-\(live.device)-\(suffix())", keepAlive: 30)
        let out = "remote/\(live.device)/\(session)/out"
        let input = "remote/\(live.device)/\(session)/in"
        try await phone.subscribe(out)
        try await agent.subscribe(input)
        try await agent.publish(out, Data([0x02, 0x01, 0xFF]))
        try await phone.publish(input, Data([0x02, 0x01, 0x80]))
        await eventually("both delivered") { atPhone.snapshot == [Data([0x02, 0x01, 0xFF])] && atAgent.snapshot == [Data([0x02, 0x01, 0x80])] }
        await agent.disconnect()
        await phone.disconnect()
    }

    func testRolesCannotCrossTheirTopics() async throws {
        let live = try live()
        let session = "live-\(suffix())"
        for (name, topic) in [
            ("the topic the phone publishes on", "remote/\(live.device)/\(session)/in"),
            ("another device", "remote/other-device/\(session)/out"),
        ] {
            // IoT may close the connection after a denial, so each check gets its own.
            let phone = transport(live, token: live.phoneToken)
            try await phone.connect(clientID: "phone-\(live.device)-\(suffix())", keepAlive: 30)
            do {
                try await phone.subscribe(topic)
                XCTFail("phone subscribed to \(name)")
            } catch {
                // Denied by the policy.
            }
            await phone.disconnect()
        }
    }

    func testBadTokenAndWrongRoleAreRefused() async throws {
        let live = try live()
        for (name, token, clientID) in [
            ("bad token", "wrong-token", "agent-\(live.device)-\(suffix())"),
            ("phone token with an agent client id", live.phoneToken, "agent-\(live.device)-\(suffix())"),
            ("agent token with another device's client id", live.agentToken, "agent-other-\(suffix())"),
        ] {
            let client = transport(live, token: token)
            do {
                try await client.connect(clientID: clientID, keepAlive: 30)
                XCTFail("\(name) was accepted")
                await client.disconnect()
            } catch {
                // IoT closes the connection without a CONNACK.
            }
        }
    }

    func testSessionLinkPairSurvivesReconnect() async throws {
        let live = try live()
        let session = "live-\(suffix())"
        func makeLink(_ role: LinkRole, _ client: MqttTransport) throws -> SessionLink {
            try SessionLink(SessionLinkConfig(
                transport: client, role: role, deviceID: live.device, sessionID: session,
                clientIDPrefix: "\(role == .agent ? "agent" : "phone")-\(live.device)", ackEvery: 4, ackInterval: 0.2,
                session: { config in
                    var config = config
                    config.sleep = { _ in try await Task.sleep(nanoseconds: 200_000_000) }
                    return config
                }))
        }
        let agentTransport = transport(live, token: live.agentToken)
        let phoneTransport = transport(live, token: live.phoneToken)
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
