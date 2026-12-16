import XCTest
@testable import RemoteCore

final class NoiseTests: XCTestCase {
    private struct Vector: Decodable {
        struct Message: Decodable { var payload: String; var ciphertext: String }
        var protocol_name: String
        var init_prologue: String
        var init_static: String
        var init_ephemeral: String
        var init_remote_static: String
        var resp_prologue: String
        var resp_static: String
        var resp_ephemeral: String
        var handshake_hash: String
        var messages: [Message]
    }

    private struct File: Decodable { var vectors: [Vector] }

    private func hex(_ text: String) -> Data {
        var data = Data()
        var index = text.startIndex
        while index < text.endIndex {
            let next = text.index(index, offsetBy: 2)
            data.append(UInt8(text[index..<next], radix: 16)!)
            index = next
        }
        return data
    }

    private func hexString(_ data: Data) -> String { data.map { String(format: "%02x", $0) }.joined() }

    private func loadVector() throws -> Vector {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("testdata/noise-ik-vector.json")
        return try JSONDecoder().decode(File.self, from: Data(contentsOf: url)).vectors[0]
    }

    func testMatchesPublishedIKVector() throws {
        let vector = try loadVector()
        XCTAssertEqual(vector.protocol_name, NoiseHandshake.protocolName)
        let initiator = try NoiseHandshake(
            role: .initiator, staticKey: NoiseKeyPair(privateKeyBytes: hex(vector.init_static)),
            remoteStatic: hex(vector.init_remote_static), prologue: hex(vector.init_prologue),
            makeEphemeral: { try! NoiseKeyPair(privateKeyBytes: self.hex(vector.init_ephemeral)) })
        let responder = try NoiseHandshake(
            role: .responder, staticKey: NoiseKeyPair(privateKeyBytes: hex(vector.resp_static)),
            prologue: hex(vector.resp_prologue),
            makeEphemeral: { try! NoiseKeyPair(privateKeyBytes: self.hex(vector.resp_ephemeral)) })

        let first = try initiator.writeMessage(payload: hex(vector.messages[0].payload))
        XCTAssertEqual(hexString(first), vector.messages[0].ciphertext)
        XCTAssertEqual(try responder.readMessage(first), hex(vector.messages[0].payload))
        XCTAssertEqual(responder.remoteStaticKey, initiator.remoteStaticKey.map { _ in try! NoiseKeyPair(privateKeyBytes: hex(vector.init_static)).publicKey })

        let second = try responder.writeMessage(payload: hex(vector.messages[1].payload))
        XCTAssertEqual(hexString(second), vector.messages[1].ciphertext)
        XCTAssertEqual(try initiator.readMessage(second), hex(vector.messages[1].payload))

        XCTAssertEqual(hexString(initiator.handshakeHash), vector.handshake_hash)
        XCTAssertEqual(hexString(responder.handshakeHash), vector.handshake_hash)

        var initiatorCipher = try initiator.finish()
        var responderCipher = try responder.finish()
        for (index, message) in vector.messages.enumerated().dropFirst(2) {
            let fromInitiator = index % 2 == 0
            if fromInitiator {
                let sealed = try initiatorCipher.send.encrypt(hex(message.payload))
                XCTAssertEqual(hexString(sealed), message.ciphertext)
                XCTAssertEqual(try responderCipher.receive.decrypt(sealed), hex(message.payload))
            } else {
                let sealed = try responderCipher.send.encrypt(hex(message.payload))
                XCTAssertEqual(hexString(sealed), message.ciphertext)
                XCTAssertEqual(try initiatorCipher.receive.decrypt(sealed), hex(message.payload))
            }
        }
    }

    func testRandomKeysHandshakeAndAuthenticatePeer() throws {
        let agent = NoiseKeyPair()
        let phone = NoiseKeyPair()
        let initiator = try NoiseHandshake(role: .initiator, staticKey: phone, remoteStatic: agent.publicKey, prologue: Data("mac1".utf8))
        let responder = try NoiseHandshake(role: .responder, staticKey: agent, prologue: Data("mac1".utf8))
        XCTAssertEqual(try responder.readMessage(initiator.writeMessage(payload: Data("pair".utf8))), Data("pair".utf8))
        XCTAssertEqual(responder.remoteStaticKey, phone.publicKey)
        _ = try initiator.readMessage(responder.writeMessage())
        XCTAssertEqual(initiator.handshakeHash, responder.handshakeHash)
        XCTAssertTrue(initiator.isComplete && responder.isComplete)
    }

    func testWrongAgentKeyFails() throws {
        let initiator = try NoiseHandshake(role: .initiator, staticKey: NoiseKeyPair(), remoteStatic: NoiseKeyPair().publicKey)
        let responder = try NoiseHandshake(role: .responder, staticKey: NoiseKeyPair())
        XCTAssertThrowsError(try responder.readMessage(initiator.writeMessage()))
    }

    func testPrologueMismatchFails() throws {
        let agent = NoiseKeyPair()
        let initiator = try NoiseHandshake(role: .initiator, staticKey: NoiseKeyPair(), remoteStatic: agent.publicKey, prologue: Data("a".utf8))
        let responder = try NoiseHandshake(role: .responder, staticKey: agent, prologue: Data("b".utf8))
        XCTAssertThrowsError(try responder.readMessage(initiator.writeMessage()))
    }

    func testTamperedHandshakeFails() throws {
        let agent = NoiseKeyPair()
        let initiator = try NoiseHandshake(role: .initiator, staticKey: NoiseKeyPair(), remoteStatic: agent.publicKey)
        let responder = try NoiseHandshake(role: .responder, staticKey: agent)
        var message = try initiator.writeMessage(payload: Data("x".utf8))
        message[message.count - 1] ^= 1
        XCTAssertThrowsError(try responder.readMessage(message))
    }

    func testMisuseIsRejected() throws {
        let agent = NoiseKeyPair()
        let initiator = try NoiseHandshake(role: .initiator, staticKey: NoiseKeyPair(), remoteStatic: agent.publicKey)
        XCTAssertThrowsError(try initiator.finish())
        XCTAssertThrowsError(try initiator.readMessage(Data(count: 100)))
        XCTAssertThrowsError(try NoiseHandshake(role: .initiator, staticKey: NoiseKeyPair(), remoteStatic: Data(count: 5)))
        let responder = try NoiseHandshake(role: .responder, staticKey: agent)
        XCTAssertThrowsError(try responder.readMessage(Data(count: 10)))
    }

    func testExplicitNonceSealOpenIsStateless() throws {
        let agent = NoiseKeyPair()
        let phone = NoiseKeyPair()
        let initiator = try NoiseHandshake(role: .initiator, staticKey: phone, remoteStatic: agent.publicKey)
        let responder = try NoiseHandshake(role: .responder, staticKey: agent)
        _ = try responder.readMessage(initiator.writeMessage())
        _ = try initiator.readMessage(responder.writeMessage())
        let phoneCipher = try initiator.finish()
        let agentCipher = try responder.finish()
        let late = try phoneCipher.send.seal(nonce: 7, Data("late".utf8))
        let early = try phoneCipher.send.seal(nonce: 3, Data("early".utf8))
        XCTAssertEqual(try agentCipher.receive.open(nonce: 3, early), Data("early".utf8))
        XCTAssertEqual(try agentCipher.receive.open(nonce: 7, late), Data("late".utf8))
        XCTAssertThrowsError(try agentCipher.receive.open(nonce: 8, late))
    }
}
