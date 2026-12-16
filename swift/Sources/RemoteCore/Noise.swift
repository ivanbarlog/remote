import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// A Curve25519 key pair for Noise.
public struct NoiseKeyPair {
    public let privateKey: Curve25519.KeyAgreement.PrivateKey
    public var publicKey: Data { privateKey.publicKey.rawRepresentation }

    public init() { privateKey = Curve25519.KeyAgreement.PrivateKey() }
    public init(privateKeyBytes: Data) throws { privateKey = try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: privateKeyBytes) }
}

public enum NoiseError: Error, Equatable {
    case badMessage, decryptFailed, handshakeComplete, handshakeIncomplete, wrongTurn, badKey
}

/// `Noise_IK_25519_ChaChaPoly_SHA256` (revision 34), built on CryptoKit. IK fits this app because the QR code
/// gives the phone the agent's static key, so the first connection and every later one use the same pattern.
///
/// ```
/// <- s
/// ...
/// -> e, es, s, ss
/// <- e, ee, se
/// ```
///
/// Not thread safe. The initiator writes first, the responder reads first.
public final class NoiseHandshake {
    public enum Role: Equatable { case initiator, responder }

    public static let protocolName = "Noise_IK_25519_ChaChaPoly_SHA256"

    public let role: Role
    private var symmetric: SymmetricState
    private let staticKey: NoiseKeyPair
    private var ephemeral: NoiseKeyPair?
    private var remoteStatic: Curve25519.KeyAgreement.PublicKey?
    private var remoteEphemeral: Curve25519.KeyAgreement.PublicKey?
    private let makeEphemeral: () -> NoiseKeyPair
    private var step = 0

    /// The peer's static public key. For the responder it is known after the first message is read.
    public var remoteStaticKey: Data? { remoteStatic?.rawRepresentation }
    public var handshakeHash: Data { symmetric.handshakeHash }
    public var isComplete: Bool { step == 2 }

    /// - Parameters:
    ///   - remoteStatic: the responder's static key. Required for the initiator, ignored for the responder.
    ///   - makeEphemeral: ephemeral key source, replaceable for test vectors.
    public init(
        role: Role, staticKey: NoiseKeyPair, remoteStatic: Data? = nil, prologue: Data = Data(),
        makeEphemeral: @escaping () -> NoiseKeyPair = { NoiseKeyPair() }
    ) throws {
        self.role = role
        self.staticKey = staticKey
        self.makeEphemeral = makeEphemeral
        symmetric = SymmetricState(protocolName: NoiseHandshake.protocolName)
        symmetric.mixHash(prologue)
        switch role {
        case .initiator:
            guard let remoteStatic, let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: remoteStatic) else {
                throw NoiseError.badKey
            }
            self.remoteStatic = key
            symmetric.mixHash(remoteStatic)
        case .responder:
            symmetric.mixHash(staticKey.publicKey)
        }
    }

    /// Writes the next handshake message carrying `payload`.
    public func writeMessage(payload: Data = Data()) throws -> Data {
        guard !isComplete else { throw NoiseError.handshakeComplete }
        switch (role, step) {
        case (.initiator, 0): return try writeInitiatorFirst(payload)
        case (.responder, 1): return try writeResponderReply(payload)
        default: throw NoiseError.wrongTurn
        }
    }

    /// Reads the next handshake message and returns its payload.
    public func readMessage(_ message: Data) throws -> Data {
        guard !isComplete else { throw NoiseError.handshakeComplete }
        switch (role, step) {
        case (.responder, 0): return try readInitiatorFirst(message)
        case (.initiator, 1): return try readResponderReply(message)
        default: throw NoiseError.wrongTurn
        }
    }

    /// Splits into transport keys once both messages are done.
    public func finish() throws -> NoiseCipherPair {
        guard isComplete else { throw NoiseError.handshakeIncomplete }
        let (first, second) = symmetric.split()
        return role == .initiator
            ? NoiseCipherPair(send: first, receive: second, handshakeHash: handshakeHash)
            : NoiseCipherPair(send: second, receive: first, handshakeHash: handshakeHash)
    }

    private func writeInitiatorFirst(_ payload: Data) throws -> Data {
        guard let remoteStatic else { throw NoiseError.badKey }
        let e = makeEphemeral()
        ephemeral = e
        var out = e.publicKey
        symmetric.mixHash(e.publicKey)
        try symmetric.mixKey(dh(e, remoteStatic))
        out += try symmetric.encryptAndHash(staticKey.publicKey)
        try symmetric.mixKey(dh(staticKey, remoteStatic))
        out += try symmetric.encryptAndHash(payload)
        step = 1
        return out
    }

    private func readInitiatorFirst(_ message: Data) throws -> Data {
        guard message.count >= 32 + 48 + 16 else { throw NoiseError.badMessage }
        let bytes = [UInt8](message)
        let re = try publicKey(Data(bytes[0..<32]))
        remoteEphemeral = re
        symmetric.mixHash(Data(bytes[0..<32]))
        try symmetric.mixKey(dh(staticKey, re))
        let rs = try symmetric.decryptAndHash(Data(bytes[32..<80]))
        remoteStatic = try publicKey(rs)
        try symmetric.mixKey(dh(staticKey, remoteStatic!))
        let payload = try symmetric.decryptAndHash(Data(bytes[80...]))
        step = 1
        return payload
    }

    private func writeResponderReply(_ payload: Data) throws -> Data {
        guard let re = remoteEphemeral, let rs = remoteStatic else { throw NoiseError.wrongTurn }
        let e = makeEphemeral()
        ephemeral = e
        var out = e.publicKey
        symmetric.mixHash(e.publicKey)
        try symmetric.mixKey(dh(e, re))
        try symmetric.mixKey(dh(e, rs))
        out += try symmetric.encryptAndHash(payload)
        step = 2
        return out
    }

    private func readResponderReply(_ message: Data) throws -> Data {
        guard message.count >= 32 + 16, let e = ephemeral else { throw NoiseError.badMessage }
        let bytes = [UInt8](message)
        let re = try publicKey(Data(bytes[0..<32]))
        symmetric.mixHash(Data(bytes[0..<32]))
        try symmetric.mixKey(dh(e, re))
        try symmetric.mixKey(dh(staticKey, re))
        let payload = try symmetric.decryptAndHash(Data(bytes[32...]))
        step = 2
        return payload
    }

    private func publicKey(_ bytes: Data) throws -> Curve25519.KeyAgreement.PublicKey {
        guard let key = try? Curve25519.KeyAgreement.PublicKey(rawRepresentation: bytes) else { throw NoiseError.badKey }
        return key
    }

    private func dh(_ pair: NoiseKeyPair, _ remote: Curve25519.KeyAgreement.PublicKey) throws -> Data {
        guard let secret = try? pair.privateKey.sharedSecretFromKeyAgreement(with: remote) else { throw NoiseError.badKey }
        return secret.withUnsafeBytes { Data($0) }
    }
}

/// The two transport ciphers after a handshake.
public struct NoiseCipherPair {
    public var send: NoiseCipherState
    public var receive: NoiseCipherState
    public let handshakeHash: Data
}

/// ChaCha20-Poly1305 with a 64-bit counter nonce (Noise `CipherState`).
public struct NoiseCipherState {
    fileprivate let key: SymmetricKey
    public private(set) var nonce: UInt64 = 0

    fileprivate init(key: SymmetricKey) { self.key = key }

    /// Encrypts with the next counter value. Returns ciphertext followed by the 16 byte tag.
    public mutating func encrypt(_ plaintext: Data, associatedData: Data = Data()) throws -> Data {
        let sealed = try NoiseCipherState.seal(key: key, nonce: nonce, plaintext: plaintext, associatedData: associatedData)
        nonce += 1
        return sealed
    }

    /// Decrypts with the next counter value. Counters advance only on success.
    public mutating func decrypt(_ ciphertext: Data, associatedData: Data = Data()) throws -> Data {
        let plain = try NoiseCipherState.open(key: key, nonce: nonce, ciphertext: ciphertext, associatedData: associatedData)
        nonce += 1
        return plain
    }

    /// Stateless forms with an explicit nonce, for transports where frames can be lost or reordered.
    public func seal(nonce: UInt64, _ plaintext: Data, associatedData: Data = Data()) throws -> Data {
        try NoiseCipherState.seal(key: key, nonce: nonce, plaintext: plaintext, associatedData: associatedData)
    }

    public func open(nonce: UInt64, _ ciphertext: Data, associatedData: Data = Data()) throws -> Data {
        try NoiseCipherState.open(key: key, nonce: nonce, ciphertext: ciphertext, associatedData: associatedData)
    }

    fileprivate static func chachaNonce(_ counter: UInt64) throws -> ChaChaPoly.Nonce {
        var bytes = Data(count: 4)
        withUnsafeBytes(of: counter.littleEndian) { bytes.append(contentsOf: $0) }
        return try ChaChaPoly.Nonce(data: bytes)
    }

    fileprivate static func seal(key: SymmetricKey, nonce: UInt64, plaintext: Data, associatedData: Data) throws -> Data {
        let box = try ChaChaPoly.seal(plaintext, using: key, nonce: chachaNonce(nonce), authenticating: associatedData)
        return box.ciphertext + box.tag
    }

    fileprivate static func open(key: SymmetricKey, nonce: UInt64, ciphertext: Data, associatedData: Data) throws -> Data {
        guard ciphertext.count >= 16 else { throw NoiseError.decryptFailed }
        let split = ciphertext.count - 16
        let bytes = [UInt8](ciphertext)
        do {
            let box = try ChaChaPoly.SealedBox(
                nonce: chachaNonce(nonce), ciphertext: Data(bytes[0..<split]), tag: Data(bytes[split...]))
            return try ChaChaPoly.open(box, using: key, authenticating: associatedData)
        } catch {
            throw NoiseError.decryptFailed
        }
    }
}

private struct SymmetricState {
    private var chainingKey: Data
    private var hash: Data
    private var cipherKey: SymmetricKey?
    private var counter: UInt64 = 0

    var handshakeHash: Data { hash }

    init(protocolName: String) {
        let name = Data(protocolName.utf8)
        precondition(name.count <= 32, "protocol name must fit the hash length")
        hash = name + Data(count: 32 - name.count)
        chainingKey = hash
    }

    mutating func mixHash(_ data: Data) {
        hash = Data(SHA256.hash(data: hash + data))
    }

    mutating func mixKey(_ input: Data) {
        let (next, key) = SymmetricState.hkdf(chainingKey: chainingKey, input: input)
        chainingKey = next
        cipherKey = SymmetricKey(data: key)
        counter = 0
    }

    mutating func encryptAndHash(_ plaintext: Data) throws -> Data {
        guard let cipherKey else {
            mixHash(plaintext)
            return plaintext
        }
        let sealed = try NoiseCipherState.seal(key: cipherKey, nonce: counter, plaintext: plaintext, associatedData: hash)
        counter += 1
        mixHash(sealed)
        return sealed
    }

    mutating func decryptAndHash(_ ciphertext: Data) throws -> Data {
        guard let cipherKey else {
            mixHash(ciphertext)
            return ciphertext
        }
        let plain = try NoiseCipherState.open(key: cipherKey, nonce: counter, ciphertext: ciphertext, associatedData: hash)
        counter += 1
        mixHash(ciphertext)
        return plain
    }

    func split() -> (NoiseCipherState, NoiseCipherState) {
        let (first, second) = SymmetricState.hkdf(chainingKey: chainingKey, input: Data())
        return (NoiseCipherState(key: SymmetricKey(data: first)), NoiseCipherState(key: SymmetricKey(data: second)))
    }

    /// Noise HKDF with two outputs, HMAC-SHA256 based.
    private static func hkdf(chainingKey: Data, input: Data) -> (Data, Data) {
        let temp = SymmetricKey(data: Data(HMAC<SHA256>.authenticationCode(for: input, using: SymmetricKey(data: chainingKey))))
        let first = Data(HMAC<SHA256>.authenticationCode(for: Data([1]), using: temp))
        let second = Data(HMAC<SHA256>.authenticationCode(for: first + Data([2]), using: temp))
        return (first, second)
    }
}
