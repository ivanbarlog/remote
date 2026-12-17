import Foundation

public enum LinkRole: Equatable {
    case agent, phone
}

public struct SessionLinkConfig {
    public var transport: Transport
    public var role: LinkRole
    public var scope: String
    public var deviceID: String
    public var sessionID: String
    public var clientIDPrefix: String
    public var replayLimit: Int
    public var ackEvery: Int
    /// Idle ack interval in seconds.
    public var ackInterval: TimeInterval
    public var maxChunkBytes: Int
    /// End-to-end encryption. Nil sends everything in plaintext, which only tests and the loopback mode do.
    public var security: SecureChannel?
    public var session: (SessionConfig) -> SessionConfig

    public init(
        transport: Transport,
        role: LinkRole,
        scope: String = "remote",
        deviceID: String,
        sessionID: String,
        clientIDPrefix: String,
        replayLimit: Int = ReliableChannel.defaultReplayLimit,
        ackEvery: Int = 16,
        ackInterval: TimeInterval = 1,
        maxChunkBytes: Int = Chunk.defaultMaxChunkBytes,
        security: SecureChannel? = nil,
        session: @escaping (SessionConfig) -> SessionConfig = { $0 }
    ) {
        self.transport = transport
        self.role = role
        self.scope = scope
        self.deviceID = deviceID
        self.sessionID = sessionID
        self.clientIDPrefix = clientIDPrefix
        self.replayLimit = replayLimit
        self.ackEvery = ackEvery
        self.ackInterval = ackInterval
        self.maxChunkBytes = maxChunkBytes
        self.security = security
        self.session = session
    }
}

/// One end of a terminal session: reconnects with `SessionMachine`, sequences `data` with
/// `ReliableChannel`, chunks large frames and reassembles them.
///
/// The agent publishes on `<session>/out` and subscribes to `<session>/in`. The phone does the opposite.
/// Every frame type travels on the sender's own topic, so neither side receives its own messages.
/// Frames sent while disconnected are kept in the replay buffer and go out after the next `hello`.
public final class SessionLink {
    public var onData: ((Data) -> Void)?
    public var onControl: ((Message) -> Void)?
    /// Called when the peer could not replay everything. The agent should send a snapshot.
    public var onLostOutput: (() -> Void)?
    /// Called for every `hello` from the peer, so the peer is known to be subscribed. The phone sends its size here.
    public var onPeerHello: (() async -> Void)?
    /// Called when the peer restarted (new process). The phone's terminal may now show stale content until the
    /// agent redraws.
    public var onPeerRestarted: (() -> Void)?
    /// Called when the agent refuses the phone (for example after revocation). The reason is not authenticated.
    public var onRefused: ((String) -> Void)?
    /// Called after each successful connect and subscribe, before `hello` is sent.
    public var onConnected: (() -> Void)?
    public var onState: ((SessionState) -> Void)?

    private let config: SessionLinkConfig
    private let channel: ReliableChannel
    private let sendTopic: String
    private let receiveTopic: String
    private let lock = NSLock()
    private var currentState: SessionState = .disconnected
    private var transportUp = false
    private var reassembler = Chunk.Reassembler()
    private var counters = LinkStats()

    public init(_ config: SessionLinkConfig) throws {
        self.config = config
        channel = ReliableChannel(replayLimit: config.replayLimit, ackEvery: config.ackEvery)
        let outTopic = try Topic.build(
            scope: config.scope, group: config.deviceID,
            channel: Topic.sessionChannel(sessionID: config.sessionID, name: "out"))
        let inTopic = try Topic.build(
            scope: config.scope, group: config.deviceID,
            channel: Topic.sessionChannel(sessionID: config.sessionID, name: "in"))
        sendTopic = config.role == .agent ? outTopic : inTopic
        receiveTopic = config.role == .agent ? inTopic : outTopic
    }

    public var state: SessionState { lock.lock(); defer { lock.unlock() }; return currentState }
    public var unackedBytes: Int { channel.unackedBytes }
    /// Traffic since this link was created.
    public var stats: LinkStats { lock.lock(); defer { lock.unlock() }; return counters }

    private func count(_ update: (inout LinkStats) -> Void) {
        lock.lock(); update(&counters); lock.unlock()
    }

    /// Runs until the task is cancelled. It can run again afterwards (the app does this when it returns from the
    /// background), and the replay buffer carries over. Each run has its own inbox, because cancelling the
    /// iteration of an `AsyncStream` terminates it.
    public func run() async {
        let (inbox, inboxContinuation) = AsyncStream<Data>.makeStream()
        defer { inboxContinuation.finish() }
        config.transport.setOnMessage { [weak self, inboxContinuation, receiveTopic] topic, payload in
            guard topic == receiveTopic else { return }
            self?.count { $0.countIn(payload.count) }
            inboxContinuation.yield(payload)
        }
        let userHooks = config.session(SessionConfig(transport: config.transport, clientIDPrefix: config.clientIDPrefix))
        var sessionConfig = userHooks
        let userOnState = userHooks.onState
        sessionConfig.onState = { [weak self] state in
            self?.setState(state)
            userOnState?(state)
            self?.onState?(state)
        }
        sessionConfig.onConnected = { [weak self] _ in
            guard let self else { return }
            try await self.config.transport.subscribe(self.receiveTopic)
            self.setTransportUp(true)
            self.count { $0.connects += 1 }
            self.onConnected?()
            await self.greetPeer()
        }
        let machine = SessionMachine(sessionConfig)

        let processor = Task { [weak self, inbox] in
            for await payload in inbox {
                guard let self else { return }
                await self.handle(payload)
            }
        }
        let acker = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                try? await Task.sleep(nanoseconds: UInt64(self.config.ackInterval * 1e9))
                if let retry = self.config.security?.handshakeRetry() { await self.publish(retry, plain: true) }
                if let ack = self.channel.pendingAck() { await self.publish(ack) }
                if let probe = self.channel.probe(), await self.publish(probe) { self.count { $0.probes += 1 } }
            }
        }
        await machine.run()
        acker.cancel()
        processor.cancel()
    }

    /// Sequences `bytes` as a `data` frame and publishes it when connected.
    public func send(_ bytes: Data) async {
        await publish(channel.send(bytes))
    }

    /// Agent: ends the session with `phoneKey` if it is the current peer. The phone is told, then its keys are dropped.
    public func dropPeer(_ phoneKey: Data, reason: String = "revoked") async {
        guard let security = config.security, security.peerKey == phoneKey else { return }
        var close = Message(kind: .close)
        close.reason = reason
        await publish(close)
        security.reset(ifPeer: phoneKey)
    }

    /// Sends a `resize`, `signal` or `close` frame. These are not replayed.
    public func sendControl(_ message: Message) async {
        await publish(message)
    }

    private func setState(_ value: SessionState) {
        lock.lock()
        currentState = value
        transportUp = value == .connected
        lock.unlock()
    }

    private func setTransportUp(_ value: Bool) {
        lock.lock(); transportUp = value; lock.unlock()
    }

    private func isConnected() -> Bool {
        lock.lock(); defer { lock.unlock() }
        return transportUp
    }

    /// The phone starts a handshake, the agent greets a phone it already has a session with.
    private func greetPeer() async {
        guard let security = config.security else {
            await publish(channel.makeHello())
            return
        }
        if config.role == .phone, let first = try? security.beginHandshake() {
            await publish(first, plain: true)
        } else if security.isEstablished {
            await publish(channel.makeHello())
        } else if let ask = security.needHandshakeFrame() {
            // A new agent process: a phone that is still connected to the old one handshakes again.
            await publish(ask, plain: true)
        }
    }

    /// Returns whether the frame went out.
    @discardableResult
    private func publish(_ message: Message, plain: Bool = false) async -> Bool {
        guard isConnected() else { return false }
        var frame = message.encode()
        if let security = config.security, !plain {
            guard let sealed = try? security.seal(frame) else { return false } // stays in the replay buffer
            frame = sealed.encode()
        }
        do {
            if frame.count <= config.maxChunkBytes {
                try await config.transport.publish(sendTopic, frame)
                count { $0.countOut(frame.count) }
            } else {
                for piece in try Chunk.split(frame, maxChunkBytes: config.maxChunkBytes) {
                    try await config.transport.publish(sendTopic, piece)
                    count { $0.countOut(piece.count) }
                }
            }
        } catch {
            // The frame stays in the replay buffer and goes out after the next hello.
            count { $0.failedPublishes += 1 }
            return false
        }
        return true
    }

    private func handle(_ payload: Data) async {
        guard let frame = unchunk(payload), let message = try? Message.decode(frame) else { return }
        guard let security = config.security else {
            await process(message)
            return
        }
        switch message.kind {
        case .handshake, .close:
            let output = security.receive(message)
            for reply in output.frames { await publish(reply, plain: true) }
            await handle(event: output.event)
        case .sealed:
            guard let plain = security.open(message), let inner = try? Message.decode(plain) else {
                if config.role == .agent, let ask = security.needHandshakeFrame() { await publish(ask, plain: true) }
                return
            }
            await process(inner)
        default:
            return // plaintext application frames are never accepted when encryption is on
        }
    }

    private func handle(event: SecureChannel.Event) async {
        switch event {
        case .none: return
        case .established: await publish(channel.makeHello())
        case .refused(let reason): onRefused?(reason)
        case .needHandshake:
            if let first = try? config.security?.beginHandshake() { await publish(first, plain: true) }
        }
    }

    private func process(_ message: Message) async {
        let received = channel.receive(message)
        for bytes in received.payloads { onData?(bytes) }
        for control in received.control { onControl?(control) }
        if received.peerRestarted { onPeerRestarted?() }
        if received.lostOutput { onLostOutput?() }
        for outgoing in received.outgoing { await publish(outgoing) }
        if received.peerHello { await onPeerHello?() }
    }

    private func unchunk(_ payload: Data) -> Data? {
        guard Chunk.isChunk(payload) else { return payload }
        lock.lock(); defer { lock.unlock() }
        return (try? reassembler.add(payload)) ?? nil
    }
}
