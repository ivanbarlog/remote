import XCTest
@testable import RemoteCore

/// Deterministic generator, so a failing seed can be replayed.
private struct SplitMix: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}

private final class Bytes {
    private let lock = NSLock()
    private var data = Data()
    func append(_ more: Data) { lock.lock(); data.append(more); lock.unlock() }
    var value: Data { lock.lock(); defer { lock.unlock() }; return data }
}

/// Random traffic in both directions with random network drops of either side, end-to-end encrypted. Every byte
/// must arrive exactly once and in order.
final class SoakTests: XCTestCase {
    private func link(_ role: LinkRole, broker: FakeBroker, key: NoiseKeyPair, agentKey: Data, allow: AllowList, secret: Data, sink: Bytes) throws -> (SessionLink, FakeTransport) {
        let transport = broker.makeClient()
        let security = SecureChannel(
            role: role, staticKey: key, agentKey: role == .phone ? agentKey : nil, deviceID: "mac1", sessionID: "soak",
            pairingPayload: role == .phone ? secret : Data(),
            authorize: { phoneKey, payload in allow.authorize(phoneKey: phoneKey, payload: payload) })
        let link = try SessionLink(SessionLinkConfig(
            transport: transport, role: role, deviceID: "mac1", sessionID: "soak",
            clientIDPrefix: role == .agent ? "agent-mac1" : "phone-mac1", ackEvery: 8, ackInterval: 0.01,
            maxChunkBytes: 2048, security: security,
            session: { config in
                var config = config
                config.stableAfter = 1e6
                config.sleep = { seconds in
                    if seconds >= 1e6 {
                        while !Task.isCancelled { try await Task.sleep(nanoseconds: 1_000_000) }
                        throw CancellationError()
                    }
                    try await Task.sleep(nanoseconds: 2_000_000)
                }
                return config
            }))
        link.onData = { sink.append($0) }
        return (link, transport)
    }

    private func eventually(_ message: String, timeout: TimeInterval = 20, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 5_000_000) }
        XCTAssertTrue(condition(), message)
    }

    func testRandomTrafficAndDrops() async throws {
        for seed in [1, 2, 3] as [UInt64] {
            try await soak(seed: seed, rounds: 150)
        }
    }

    private func soak(seed: UInt64, rounds: Int) async throws {
        var random = SplitMix(state: seed)
        let broker = FakeBroker()
        let agentKey = NoiseKeyPair()
        let allow = try AllowList(store: MemoryAllowListStore())
        let secret = try allow.makeOffer()
        let atPhone = Bytes(), atAgent = Bytes()
        let (agent, agentTransport) = try link(.agent, broker: broker, key: agentKey, agentKey: agentKey.publicKey, allow: allow, secret: secret, sink: atAgent)
        let (phone, phoneTransport) = try link(.phone, broker: broker, key: NoiseKeyPair(), agentKey: agentKey.publicKey, allow: allow, secret: secret, sink: atPhone)
        let agentTask = Task { await agent.run() }
        let phoneTask = Task { await phone.run() }
        await eventually("seed \(seed): connected") { agent.state == .connected && phone.state == .connected }

        var sentByAgent = Data(), sentByPhone = Data()
        var drops = 0
        for round in 0..<rounds {
            let roll = Int.random(in: 0..<100, using: &random)
            // Mostly small terminal-sized writes, sometimes a frame large enough to be chunked.
            let size = roll < 5 ? Int.random(in: 3000...9000, using: &random) : Int.random(in: 1...200, using: &random)
            let payload = Data((0..<size).map { _ in UInt8.random(in: 0...255, using: &random) })
            switch roll {
            case 0..<45:
                sentByAgent.append(payload)
                await agent.send(payload)
            case 45..<80:
                sentByPhone.append(payload)
                await phone.send(payload)
            case 80..<92:
                broker.drop(clientID: phoneTransport.clientID)
                drops += 1
            default:
                broker.drop(clientID: agentTransport.clientID)
                drops += 1
            }
            if round % 10 == 0 { try await Task.sleep(nanoseconds: UInt64.random(in: 0...3_000_000, using: &random)) }
        }
        let agentBytes = sentByAgent, phoneBytes = sentByPhone
        await eventually("seed \(seed): agent output complete after \(drops) drops") { atPhone.value == agentBytes }
        await eventually("seed \(seed): phone input complete after \(drops) drops") { atAgent.value == phoneBytes }
        XCTAssertGreaterThan(drops, 5)
        agentTask.cancel(); phoneTask.cancel()
        await agentTask.value; await phoneTask.value
    }
}
