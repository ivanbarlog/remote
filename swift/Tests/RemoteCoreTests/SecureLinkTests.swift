import XCTest
@testable import RemoteCore

private final class Text {
    private let lock = NSLock()
    private var bytes = Data()
    func append(_ data: Data) { lock.lock(); bytes.append(data); lock.unlock() }
    var value: String { lock.lock(); defer { lock.unlock() }; return String(decoding: bytes, as: UTF8.self) }
}

private final class Strings {
    private let lock = NSLock()
    private var items: [String] = []
    func append(_ item: String) { lock.lock(); items.append(item); lock.unlock() }
    var value: [String] { lock.lock(); defer { lock.unlock() }; return items }
}

private func fastSession(_ config: SessionConfig) -> SessionConfig {
    var config = config
    config.stableAfter = 1e6
    config.sleep = { seconds in
        if seconds >= 1e6 {
            while !Task.isCancelled { try await Task.sleep(nanoseconds: 1_000_000) }
            throw CancellationError()
        }
        try await Task.sleep(nanoseconds: 5_000_000)
    }
    return config
}

private final class Relay {
    private let lock = NSLock()
    private var frames: [Data] = []
    let transport: FakeTransport

    init(broker: FakeBroker) async throws {
        transport = broker.makeClient()
        transport.setOnMessage { [weak self] _, payload in
            guard let self else { return }
            self.lock.lock(); self.frames.append(payload); self.lock.unlock()
        }
        try await transport.connect(clientID: "relay-observer", keepAlive: 30)
        try await transport.subscribe("remote/mac1/s1/#")
    }

    var seen: [Data] { lock.lock(); defer { lock.unlock() }; return frames }
}

final class SecureLinkTests: XCTestCase {
    private let agentKey = NoiseKeyPair()

    private struct Rig {
        var agent: SessionLink
        var phone: SessionLink
        var agentTransport: FakeTransport
        var phoneTransport: FakeTransport
        var agentText: Text
        var phoneText: Text
        var agentTask: Task<Void, Never>
        var phoneTask: Task<Void, Never>
    }

    private func eventually(_ message: String, timeout: TimeInterval = 5, _ condition: () -> Bool) async {
        let deadline = Date().addingTimeInterval(timeout)
        while !condition(), Date() < deadline { try? await Task.sleep(nanoseconds: 2_000_000) }
        XCTAssertTrue(condition(), message)
    }

    private func makeLink(
        _ role: LinkRole, broker: FakeBroker, security: SecureChannel, text: Text
    ) throws -> (SessionLink, FakeTransport) {
        let transport = broker.makeClient()
        let link = try SessionLink(SessionLinkConfig(
            transport: transport, role: role, deviceID: "mac1", sessionID: "s1",
            clientIDPrefix: role == .agent ? "agent-mac1" : "phone-mac1", ackEvery: 4, ackInterval: 0.02,
            security: security, session: fastSession))
        link.onData = { text.append($0) }
        return (link, transport)
    }

    private func makeSecurity(_ role: LinkRole, key: NoiseKeyPair, payload: Data = Data(), allow: AllowList? = nil) -> SecureChannel {
        SecureChannel(
            role: role, staticKey: key, agentKey: role == .phone ? agentKey.publicKey : nil, deviceID: "mac1", sessionID: "s1",
            pairingPayload: payload, authorize: { phoneKey, secret in allow?.authorize(phoneKey: phoneKey, payload: secret) ?? false })
    }

    private func start(
        broker: FakeBroker, phoneKey: NoiseKeyPair, payload: Data = Data(), allow: AllowList, onRefused: ((String) -> Void)? = nil
    ) throws -> Rig {
        let agentText = Text(), phoneText = Text()
        let (agent, agentTransport) = try makeLink(.agent, broker: broker, security: makeSecurity(.agent, key: agentKey, allow: allow), text: agentText)
        let (phone, phoneTransport) = try makeLink(.phone, broker: broker, security: makeSecurity(.phone, key: phoneKey, payload: payload), text: phoneText)
        phone.onRefused = onRefused
        let agentTask = Task { await agent.run() }
        let phoneTask = Task { await phone.run() }
        return Rig(agent: agent, phone: phone, agentTransport: agentTransport, phoneTransport: phoneTransport,
                   agentText: agentText, phoneText: phoneText, agentTask: agentTask, phoneTask: phoneTask)
    }

    private func stop(_ rig: Rig) async {
        rig.agentTask.cancel(); rig.phoneTask.cancel()
        await rig.agentTask.value; await rig.phoneTask.value
    }

    func testPairingThenEncryptedSessionWhereRelaySeesOnlyCiphertext() async throws {
        let broker = FakeBroker()
        let relay = try await Relay(broker: broker)
        let allow = try AllowList(store: MemoryAllowListStore())
        let secret = try allow.makeOffer()
        let rig = try start(broker: broker, phoneKey: NoiseKeyPair(), payload: secret, allow: allow)

        await eventually("connected") { rig.agent.state == .connected && rig.phone.state == .connected }
        await rig.agent.send(Data("TOP-SECRET-OUTPUT ".utf8))
        await rig.phone.send(Data("TOP-SECRET-INPUT".utf8))
        await eventually("delivered both ways") {
            rig.phoneText.value == "TOP-SECRET-OUTPUT " && rig.agentText.value == "TOP-SECRET-INPUT"
        }
        XCTAssertEqual(allow.list.count, 1)

        let frames = relay.seen
        XCTAssertFalse(frames.isEmpty)
        for payload in frames {
            XCTAssertNil(payload.range(of: Data("SECRET".utf8)), "plaintext visible to the relay")
            let message = try Message.decode(payload)
            XCTAssertTrue([.handshake, .sealed].contains(message.kind), "unexpected \(message.kind) on the wire")
        }
        await stop(rig)
    }

    func testUnknownPhoneWithoutSecretIsRefusedAndGetsNoData() async throws {
        let broker = FakeBroker()
        let allow = try AllowList(store: MemoryAllowListStore())
        let refused = Strings()
        let rig = try start(broker: broker, phoneKey: NoiseKeyPair(), allow: allow, onRefused: { refused.append($0) })
        await eventually("refused") { refused.value.contains("unauthorized") }
        await rig.agent.send(Data("must-not-arrive".utf8))
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(rig.phoneText.value, "")
        XCTAssertTrue(allow.list.isEmpty)
        await stop(rig)
    }

    func testPairingSecretWorksOnce() throws {
        let allow = try AllowList(store: MemoryAllowListStore())
        let secret = try allow.makeOffer()
        XCTAssertTrue(allow.authorize(phoneKey: Data(repeating: 1, count: 32), payload: secret))
        XCTAssertFalse(allow.authorize(phoneKey: Data(repeating: 2, count: 32), payload: secret))
        XCTAssertTrue(allow.authorize(phoneKey: Data(repeating: 1, count: 32), payload: Data()), "already paired")
    }

    func testPairingOfferExpires() throws {
        let clock = TestBox(Date(timeIntervalSince1970: 1000))
        let allow = try AllowList(store: MemoryAllowListStore(), now: { clock.value })
        let secret = try allow.makeOffer()
        clock.set(Date(timeIntervalSince1970: 1000 + AllowList.offerLifetime + 1))
        XCTAssertFalse(allow.authorize(phoneKey: Data(repeating: 1, count: 32), payload: secret))
    }

    func testAllowListPersistsToFile() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("allow-\(UUID().uuidString)/phones.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let first = try AllowList(store: FileAllowListStore(url: url))
        XCTAssertTrue(first.authorize(phoneKey: Data(repeating: 7, count: 32), payload: try first.makeOffer(), label: "iPhone"))
        let second = try AllowList(store: FileAllowListStore(url: url))
        XCTAssertEqual(second.list.map(\.label), ["iPhone"])
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    func testReconnectDoesFreshHandshakeAndReplaysExactlyOnce() async throws {
        let broker = FakeBroker()
        let allow = try AllowList(store: MemoryAllowListStore())
        let rig = try start(broker: broker, phoneKey: NoiseKeyPair(), payload: try allow.makeOffer(), allow: allow)
        await eventually("connected") { rig.agent.state == .connected && rig.phone.state == .connected }
        await rig.agent.send(Data("one ".utf8))
        await eventually("first") { rig.phoneText.value == "one " }

        let id = rig.phoneTransport.clientID
        broker.drop(clientID: id)
        await eventually("phone left") { rig.phone.state != .connected }
        await rig.agent.send(Data("two ".utf8))
        await rig.phone.send(Data("typed-offline".utf8))
        await eventually("phone back") { rig.phone.state == .connected && rig.phoneTransport.clientID != id }
        await eventually("replayed once, in order") { rig.phoneText.value == "one two " && rig.agentText.value == "typed-offline" }
        await stop(rig)
    }

    func testRevokedPhoneIsDroppedAtOnceAndCannotReturn() async throws {
        let broker = FakeBroker()
        let allow = try AllowList(store: MemoryAllowListStore())
        let phoneKey = NoiseKeyPair()
        let refused = Strings()
        let rig = try start(broker: broker, phoneKey: phoneKey, payload: try allow.makeOffer(), allow: allow, onRefused: { refused.append($0) })
        let closed = Strings()
        rig.phone.onControl = { if $0.kind == .close { closed.append($0.reason) } }
        allow.onRevoke = { key in Task { await rig.agent.dropPeer(key) } }

        await eventually("connected") { rig.agent.state == .connected && rig.phone.state == .connected }
        await rig.agent.send(Data("before ".utf8))
        await eventually("before delivered") { rig.phoneText.value == "before " }

        XCTAssertTrue(try allow.revoke(publicKey: phoneKey.publicKey))
        await eventually("phone told it was revoked") { closed.value == ["revoked"] }

        await rig.agent.send(Data("after".utf8))
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertEqual(rig.phoneText.value, "before ", "no data reaches a revoked phone")

        broker.drop(clientID: rig.phoneTransport.clientID)
        await eventually("reconnect is refused") { refused.value.contains("unauthorized") }
        XCTAssertEqual(rig.phoneText.value, "before ")
        await stop(rig)
    }

    func testAgentRestartIsFollowedByAnIdlePhone() async throws {
        let broker = FakeBroker()
        let allow = try AllowList(store: MemoryAllowListStore())
        let rig = try start(broker: broker, phoneKey: NoiseKeyPair(), payload: try allow.makeOffer(), allow: allow)
        let restarted = Strings()
        rig.phone.onPeerRestarted = { restarted.append("yes") }
        await eventually("connected") { rig.agent.state == .connected && rig.phone.state == .connected }
        await rig.agent.send(Data("old agent ".utf8))
        await eventually("first") { rig.phoneText.value == "old agent " }

        rig.agentTask.cancel()
        await rig.agentTask.value // the agent process is gone; the phone stays connected and idle

        let newText = Text()
        let (newAgent, _) = try makeLink(.agent, broker: broker, security: makeSecurity(.agent, key: agentKey, allow: allow), text: newText)
        let newTask = Task { await newAgent.run() }
        await eventually("new agent connected") { newAgent.state == .connected }
        await newAgent.send(Data("new agent".utf8))
        await eventually("phone follows the new agent") { rig.phoneText.value == "old agent new agent" }
        XCTAssertEqual(restarted.value, ["yes"])
        await rig.phone.send(Data("typed".utf8))
        await eventually("input reaches the new agent") { newText.value == "typed" }

        newTask.cancel(); rig.phoneTask.cancel()
        await newTask.value; await rig.phoneTask.value
    }

    func testPlaintextFramesAreIgnoredWhenEncryptionIsOn() async throws {
        let broker = FakeBroker()
        let allow = try AllowList(store: MemoryAllowListStore())
        let rig = try start(broker: broker, phoneKey: NoiseKeyPair(), payload: try allow.makeOffer(), allow: allow)
        await eventually("connected") { rig.agent.state == .connected && rig.phone.state == .connected }
        let attacker = broker.makeClient()
        try await attacker.connect(clientID: "attacker", keepAlive: 30)
        var forged = Message(kind: .data)
        forged.seq = 1
        forged.data = Data("rm -rf ~".utf8)
        try await attacker.publish("remote/mac1/s1/in", forged.encode())
        try await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(rig.agentText.value, "")
        await stop(rig)
    }
}

final class AllowListSharingTests: XCTestCase {
    func testOfferFromAnotherInstanceIsAcceptedOnce() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("allow-\(UUID().uuidString)/phones.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let running = try AllowList(store: FileAllowListStore(url: url)) // the agent serving the session
        let pairCommand = try AllowList(store: FileAllowListStore(url: url)) // `remote-agent pair`
        let secret = try pairCommand.makeOffer()
        XCTAssertTrue(running.authorize(phoneKey: Data(repeating: 5, count: 32), payload: secret))
        XCTAssertFalse(running.authorize(phoneKey: Data(repeating: 6, count: 32), payload: secret), "single use")
        XCTAssertEqual(pairCommand.list.count, 1, "the pairing is visible to the other instance")
    }

    func testOldAllowListFileStillLoads() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("allow-\(UUID().uuidString).json")
        defer { try? FileManager.default.removeItem(at: url) }
        let old = #"[{"label":"phone","pairedAt":"2026-01-01T00:00:00Z","publicKey":"AQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQEBAQE="}]"#
        try Data(old.utf8).write(to: url)
        let list = try AllowList(store: FileAllowListStore(url: url))
        XCTAssertEqual(list.list.map(\.label), ["phone"])
        XCTAssertTrue(list.authorize(phoneKey: Data(repeating: 1, count: 32), payload: Data()))
    }

    func testRevokeFromAnotherInstanceAppliesToTheNextHandshake() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("allow-\(UUID().uuidString)/phones.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let running = try AllowList(store: FileAllowListStore(url: url))
        let phone = Data(repeating: 9, count: 32)
        XCTAssertTrue(running.authorize(phoneKey: phone, payload: try running.makeOffer()))
        let cli = try AllowList(store: FileAllowListStore(url: url))
        XCTAssertTrue(try cli.revoke(publicKey: phone))
        XCTAssertFalse(running.authorize(phoneKey: phone, payload: Data()))
    }

    func testDamagedFileRefusesEveryoneInsteadOfKeepingRevokedPhonesListed() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("allow-\(UUID().uuidString)/phones.json")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let running = try AllowList(store: FileAllowListStore(url: url))
        let phone = Data(repeating: 9, count: 32)
        XCTAssertTrue(running.authorize(phoneKey: phone, payload: try running.makeOffer()))
        try Data("not json".utf8).write(to: url)
        XCTAssertFalse(running.authorize(phoneKey: phone, payload: Data()))
        XCTAssertTrue(running.list.isEmpty)
        XCTAssertThrowsError(try running.makeOffer())
    }

    func testPairingThatCannotBeSavedDoesNotUseUpTheOffer() throws {
        final class FailingStore: AllowListStore {
            var failSaves = false
            var state = AllowListState()
            func load() throws -> AllowListState { state }
            func save(_ state: AllowListState) throws {
                if failSaves { throw CocoaError(.fileWriteUnknown) }
                self.state = state
            }
        }
        let store = FailingStore()
        let list = try AllowList(store: store)
        let secret = try list.makeOffer()
        store.failSaves = true
        XCTAssertFalse(list.authorize(phoneKey: Data(repeating: 5, count: 32), payload: secret))
        store.failSaves = false
        XCTAssertTrue(list.authorize(phoneKey: Data(repeating: 5, count: 32), payload: secret), "the offer is still stored")
    }
}
