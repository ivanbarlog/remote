import XCTest
@testable import RemoteCore

final class SecureChannelTests: XCTestCase {
    private struct Pair {
        var agent: SecureChannel
        var phone: SecureChannel
        var phoneKey: NoiseKeyPair
        var agentKey: NoiseKeyPair
    }

    private func pair(authorize: @escaping PhoneAuthorizer = { _, _ in true }, payload: Data = Data()) -> Pair {
        let agentKey = NoiseKeyPair()
        let phoneKey = NoiseKeyPair()
        return Pair(
            agent: SecureChannel(role: .agent, staticKey: agentKey, deviceID: "mac1", sessionID: "s1", authorize: authorize),
            phone: SecureChannel(role: .phone, staticKey: phoneKey, agentKey: agentKey.publicKey, deviceID: "mac1", sessionID: "s1", pairingPayload: payload),
            phoneKey: phoneKey, agentKey: agentKey)
    }

    private func establish(_ pair: Pair) throws {
        let first = try pair.phone.beginHandshake()
        let reply = pair.agent.receive(first)
        XCTAssertEqual(reply.event, .established)
        XCTAssertEqual(pair.phone.receive(try XCTUnwrap(reply.frames.first)).event, .established)
    }

    func testHandshakeThenSealedFramesBothWays() throws {
        let p = pair()
        try establish(p)
        XCTAssertEqual(p.agent.peerKey, p.phoneKey.publicKey)
        XCTAssertEqual(p.phone.peerKey, p.agentKey.publicKey)
        let toAgent = try p.phone.seal(Data("input".utf8))
        XCTAssertEqual(toAgent.kind, .sealed)
        XCTAssertEqual(p.agent.open(toAgent), Data("input".utf8))
        XCTAssertEqual(p.phone.open(try p.agent.seal(Data("output".utf8))), Data("output".utf8))
    }

    func testSealedFrameDoesNotContainPlaintext() throws {
        let p = pair()
        try establish(p)
        let sealed = try p.phone.seal(Data("super-secret-password".utf8)).encode()
        XCTAssertNil(sealed.range(of: Data("secret".utf8)))
    }

    func testReplayedAndTamperedFramesAreDropped() throws {
        let p = pair()
        try establish(p)
        let frame = try p.phone.seal(Data("once".utf8))
        XCTAssertNotNil(p.agent.open(frame))
        XCTAssertNil(p.agent.open(frame), "replay")
        var tampered = try p.phone.seal(Data("x".utf8))
        tampered.data[tampered.data.count - 1] ^= 1
        XCTAssertNil(p.agent.open(tampered))
    }

    func testReorderedFramesWithinWindowAreAccepted() throws {
        let p = pair()
        try establish(p)
        let frames = try (0..<5).map { try p.phone.seal(Data("m\($0)".utf8)) }
        for index in [4, 1, 3, 0, 2] { XCTAssertEqual(p.agent.open(frames[index]), Data("m\(index)".utf8)) }
        for frame in frames { XCTAssertNil(p.agent.open(frame)) }
    }

    func testFrameOlderThanWindowIsDropped() throws {
        let p = pair()
        try establish(p)
        let old = try p.phone.seal(Data("old".utf8))
        for _ in 0..<70 { XCTAssertNotNil(p.agent.open(try p.phone.seal(Data("n".utf8)))) }
        XCTAssertNil(p.agent.open(old))
    }

    func testFramesFromAnOldSessionAreRejectedAfterRehandshake() throws {
        let p = pair()
        try establish(p)
        let stale = try p.phone.seal(Data("stale".utf8))
        try establish(p)
        XCTAssertNil(p.agent.open(stale))
    }

    func testUnauthorizedPhoneGetsPlainRefusalAndNoSession() throws {
        let p = pair(authorize: { _, _ in false })
        let output = p.agent.receive(try p.phone.beginHandshake())
        XCTAssertEqual(output.frames.first?.kind, .close)
        XCTAssertEqual(output.frames.first?.reason, "unauthorized")
        XCTAssertFalse(p.agent.isEstablished)
        XCTAssertEqual(p.phone.receive(try XCTUnwrap(output.frames.first)).event, .refused("unauthorized"))
        XCTAssertFalse(p.phone.isEstablished)
    }

    func testAgentSeesPhoneKeyAndPayload() throws {
        let seen = TestBox<(Data, Data)?>(nil)
        let p = pair(authorize: { key, payload in seen.set((key, payload)); return true }, payload: Data("pairing-secret".utf8))
        try establish(p)
        XCTAssertEqual(seen.value?.0, p.phoneKey.publicKey)
        XCTAssertEqual(seen.value?.1, Data("pairing-secret".utf8))
    }

    func testPhoneWithWrongAgentKeyIsNotAnswered() throws {
        let agent = SecureChannel(role: .agent, staticKey: NoiseKeyPair(), deviceID: "mac1", sessionID: "s1", authorize: { _, _ in true })
        let phone = SecureChannel(role: .phone, staticKey: NoiseKeyPair(), agentKey: NoiseKeyPair().publicKey, deviceID: "mac1", sessionID: "s1")
        let output = agent.receive(try phone.beginHandshake())
        XCTAssertTrue(output.frames.isEmpty)
        XCTAssertEqual(output.event, .none)
    }

    func testSessionAndDeviceBindToThePrologue() throws {
        let agentKey = NoiseKeyPair()
        let agent = SecureChannel(role: .agent, staticKey: agentKey, deviceID: "mac1", sessionID: "s1", authorize: { _, _ in true })
        let phone = SecureChannel(role: .phone, staticKey: NoiseKeyPair(), agentKey: agentKey.publicKey, deviceID: "mac1", sessionID: "other")
        XCTAssertTrue(agent.receive(try phone.beginHandshake()).frames.isEmpty)
    }

    func testAgentAsksForNewHandshakeAtMostOncePerSecond() {
        let clock = TestBox(Date(timeIntervalSince1970: 1000))
        let agent = SecureChannel(role: .agent, staticKey: NoiseKeyPair(), deviceID: "d", sessionID: "s", now: { clock.value })
        XCTAssertEqual(agent.needHandshakeFrame()?.kind, .handshake)
        XCTAssertNil(agent.needHandshakeFrame())
        clock.set(Date(timeIntervalSince1970: 1001.5))
        XCTAssertNotNil(agent.needHandshakeFrame())
    }

    func testPhoneRestartsHandshakeOnRequestAndRetries() throws {
        let clock = TestBox(Date(timeIntervalSince1970: 1000))
        let agentKey = NoiseKeyPair()
        let phone = SecureChannel(role: .phone, staticKey: NoiseKeyPair(), agentKey: agentKey.publicKey, deviceID: "d", sessionID: "s", now: { clock.value })
        _ = try phone.beginHandshake()
        XCTAssertNil(phone.handshakeRetry())
        clock.set(Date(timeIntervalSince1970: 1003))
        XCTAssertEqual(phone.handshakeRetry()?.kind, .handshake)
        XCTAssertEqual(phone.receive(Message(kind: .handshake)).event, .none, "a handshake is already in flight")
    }

    func testRequestToHandshakeWhileOneIsInFlightDoesNotCross() throws {
        let p = pair()
        let first = try p.phone.beginHandshake()
        XCTAssertEqual(p.phone.receive(Message(kind: .handshake)).event, .none)
        let reply = p.agent.receive(first)
        XCTAssertEqual(p.phone.receive(try XCTUnwrap(reply.frames.first)).event, .established)
        XCTAssertEqual(p.phone.receive(Message(kind: .handshake)).event, .needHandshake, "an established phone follows a restarted agent")
    }

    func testRevokeDropsSessionOnlyForThatPhone() throws {
        let p = pair()
        try establish(p)
        XCTAssertFalse(p.agent.reset(ifPeer: Data(repeating: 1, count: 32)))
        XCTAssertTrue(p.agent.reset(ifPeer: p.phoneKey.publicKey))
        XCTAssertNil(p.agent.open(try p.phone.seal(Data("x".utf8))))
    }
}

final class TestBox<T> {
    private let lock = NSLock()
    private var stored: T
    init(_ value: T) { stored = value }
    var value: T { lock.lock(); defer { lock.unlock() }; return stored }
    func set(_ value: T) { lock.lock(); stored = value; lock.unlock() }
}
