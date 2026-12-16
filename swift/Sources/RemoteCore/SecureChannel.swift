import Foundation

/// Decides whether a phone may open a session. Called on the agent with the phone's static public key and
/// the payload of its first handshake message (the pairing secret, empty after pairing).
public typealias PhoneAuthorizer = (_ phoneKey: Data, _ payload: Data) -> Bool

/// End-to-end encryption for one session, without any I/O. Thread safe.
///
/// The phone starts a Noise IK handshake with the agent's static key (from the QR code). The agent checks the phone's
/// static key with its `PhoneAuthorizer` before it answers. Every later frame is `sealed`: ChaChaPoly with an explicit
/// 8 byte nonce, associated data = handshake hash, and a 64 frame replay window, because MQTT can lose or reorder frames.
/// Only `handshake` frames and the agent's plaintext `close` (a refusal) travel unencrypted.
public final class SecureChannel {
    public enum Event: Equatable {
        case none
        /// A transport session is ready. Send `hello` now.
        case established
        /// The agent refused the handshake. Informational, because anyone may forge it. The reason is not authenticated.
        case refused(String)
        /// The agent has no session for us. Handshake again.
        case needHandshake
    }

    public struct Output {
        public var frames: [Message] = []
        public var event: Event = .none
    }

    public static let handshakeRetryInterval: TimeInterval = 2
    public static let needHandshakeInterval: TimeInterval = 1

    private let role: LinkRole
    private let staticKey: NoiseKeyPair
    private let agentKey: Data?
    private let prologue: Data
    private let pairingPayload: Data
    private let authorize: PhoneAuthorizer
    private let now: () -> Date
    private let lock = NSLock()

    private var handshake: NoiseHandshake?
    private var handshakeStarted: Date?
    private var session: Session?
    private var lastNeedHandshake = Date.distantPast

    private struct Session {
        var cipher: NoiseCipherPair
        var nextNonce: UInt64 = 0
        var window = ReplayWindow()
        var peerKey: Data
    }

    /// - Parameters:
    ///   - agentKey: the agent's static public key. Required for the phone.
    ///   - pairingPayload: sent inside the phone's first message. Empty when already paired.
    ///   - authorize: agent only. Defaults to refusing everyone.
    public init(
        role: LinkRole, staticKey: NoiseKeyPair, agentKey: Data? = nil, deviceID: String, sessionID: String,
        pairingPayload: Data = Data(), authorize: @escaping PhoneAuthorizer = { _, _ in false },
        now: @escaping () -> Date = Date.init
    ) {
        self.role = role
        self.staticKey = staticKey
        self.agentKey = agentKey
        self.prologue = Data("remote-v1|\(deviceID)|\(sessionID)".utf8)
        self.pairingPayload = pairingPayload
        self.authorize = authorize
        self.now = now
    }

    public var isEstablished: Bool { lock.lock(); defer { lock.unlock() }; return session != nil }
    /// The authenticated static key of the peer, once established.
    public var peerKey: Data? { lock.lock(); defer { lock.unlock() }; return session?.peerKey }

    /// Phone: starts a new handshake and returns its first message, dropping any current session.
    public func beginHandshake() throws -> Message {
        lock.lock(); defer { lock.unlock() }
        return try startHandshake()
    }

    /// Phone: the first message again when no session exists and the last attempt is older than the retry interval.
    public func handshakeRetry() -> Message? {
        lock.lock(); defer { lock.unlock() }
        guard role == .phone, session == nil, let started = handshakeStarted,
              now().timeIntervalSince(started) >= SecureChannel.handshakeRetryInterval else { return nil }
        return try? startHandshake()
    }

    /// Agent: forgets the session, for example after revoking the phone.
    public func reset() {
        lock.lock(); defer { lock.unlock() }
        session = nil
        handshake = nil
    }

    /// Agent: forgets the session when it belongs to `phoneKey`. Returns whether it did.
    @discardableResult
    public func reset(ifPeer phoneKey: Data) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard session?.peerKey == phoneKey else { return false }
        session = nil
        return true
    }

    /// Encrypts one encoded frame. Throws when there is no session yet.
    public func seal(_ plaintext: Data) throws -> Message {
        lock.lock(); defer { lock.unlock() }
        guard var current = session else { throw NoiseError.handshakeIncomplete }
        let nonce = current.nextNonce
        current.nextNonce += 1
        let ciphertext = try current.cipher.send.seal(nonce: nonce, plaintext, associatedData: current.cipher.handshakeHash)
        session = current
        var frame = Message(kind: .sealed)
        frame.data = SecureChannel.nonceBytes(nonce) + ciphertext
        return frame
    }

    /// Decrypts a `sealed` frame. Returns nil for a frame that fails authentication, is replayed, or has no session.
    public func open(_ frame: Message) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard frame.kind == .sealed, var current = session, frame.data.count >= 8 + 16 else { return nil }
        let bytes = [UInt8](frame.data)
        let nonce = bytes[0..<8].reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        guard current.window.wouldAccept(nonce),
              let plain = try? current.cipher.receive.open(
                nonce: nonce, Data(bytes[8...]), associatedData: current.cipher.handshakeHash)
        else { return nil }
        current.window.accept(nonce)
        session = current
        return plain
    }

    /// Agent: the frame that asks the phone to handshake again, at most once per second. Nil when rate limited.
    public func needHandshakeFrame() -> Message? {
        lock.lock(); defer { lock.unlock() }
        guard role == .agent, now().timeIntervalSince(lastNeedHandshake) >= SecureChannel.needHandshakeInterval else { return nil }
        lastNeedHandshake = now()
        return Message(kind: .handshake)
    }

    /// Handles a `handshake` frame or a plaintext `close` from the peer.
    public func receive(_ frame: Message) -> Output {
        lock.lock(); defer { lock.unlock() }
        switch (role, frame.kind) {
        case (.agent, .handshake): return agentReceive(frame)
        case (.phone, .handshake): return phoneReceive(frame)
        case (.phone, .close): return Output(frames: [], event: .refused(frame.reason))
        default: return Output()
        }
    }

    private func startHandshake() throws -> Message {
        guard role == .phone, let agentKey else { throw NoiseError.wrongTurn }
        let next = try NoiseHandshake(role: .initiator, staticKey: staticKey, remoteStatic: agentKey, prologue: prologue)
        var frame = Message(kind: .handshake)
        frame.data = try next.writeMessage(payload: pairingPayload)
        handshake = next
        handshakeStarted = now()
        session = nil
        return frame
    }

    private func agentReceive(_ frame: Message) -> Output {
        guard !frame.data.isEmpty,
              let responder = try? NoiseHandshake(role: .responder, staticKey: staticKey, prologue: prologue),
              let payload = try? responder.readMessage(frame.data),
              let phoneKey = responder.remoteStaticKey
        else { return Output() }
        guard authorize(phoneKey, payload) else {
            var refusal = Message(kind: .close)
            refusal.reason = "unauthorized"
            return Output(frames: [refusal], event: .none)
        }
        guard let reply = try? responder.writeMessage(), let cipher = try? responder.finish() else { return Output() }
        session = Session(cipher: cipher, peerKey: phoneKey)
        var out = Message(kind: .handshake)
        out.data = reply
        return Output(frames: [out], event: .established)
    }

    private func phoneReceive(_ frame: Message) -> Output {
        if frame.data.isEmpty {
            // A handshake in flight answers the request already. Starting another would make the agent's reply to the
            // first one unreadable (the two cross), so only a phone with a session or no handshake starts over.
            if session == nil, handshake != nil { return Output() }
            return Output(frames: [], event: .needHandshake)
        }
        guard session == nil, let current = handshake,
              (try? current.readMessage(frame.data)) != nil,
              let cipher = try? current.finish(), let agentKey
        else { return Output() }
        session = Session(cipher: cipher, peerKey: agentKey)
        handshake = nil
        return Output(frames: [], event: .established)
    }

    private static func nonceBytes(_ nonce: UInt64) -> Data {
        Data((0..<8).map { UInt8((nonce >> UInt64(8 * (7 - $0))) & 0xFF) })
    }
}

/// Accepts each nonce once, and nonces up to 64 below the highest seen.
struct ReplayWindow {
    private var highest: UInt64 = 0
    private var seen: UInt64 = 0
    private var any = false

    func wouldAccept(_ nonce: UInt64) -> Bool {
        guard any else { return true }
        if nonce > highest { return true }
        let age = highest - nonce
        return age < 64 && seen & (1 << age) == 0
    }

    mutating func accept(_ nonce: UInt64) {
        guard any else {
            any = true; highest = nonce; seen = 1
            return
        }
        if nonce > highest {
            let shift = nonce - highest
            seen = shift >= 64 ? 0 : seen << shift
            seen |= 1
            highest = nonce
        } else {
            seen |= 1 << (highest - nonce)
        }
    }
}
