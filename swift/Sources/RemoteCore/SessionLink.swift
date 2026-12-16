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
    /// Called after each successful connect and subscribe, before `hello` is sent.
    public var onConnected: (() -> Void)?
    public var onState: ((SessionState) -> Void)?

    private let config: SessionLinkConfig
    private let channel: ReliableChannel
    private let sendTopic: String
    private let receiveTopic: String
    private let inbox: AsyncStream<Data>
    private let inboxContinuation: AsyncStream<Data>.Continuation
    private let lock = NSLock()
    private var currentState: SessionState = .disconnected
    private var transportUp = false
    private var reassembler = Chunk.Reassembler()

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
        (inbox, inboxContinuation) = AsyncStream<Data>.makeStream()
    }

    public var state: SessionState { lock.lock(); defer { lock.unlock() }; return currentState }
    public var unackedBytes: Int { channel.unackedBytes }

    /// Runs until the task is cancelled.
    public func run() async {
        config.transport.setOnMessage { [inboxContinuation, receiveTopic] topic, payload in
            if topic == receiveTopic { inboxContinuation.yield(payload) }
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
            self.onConnected?()
            await self.publish(self.channel.makeHello())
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
                if let ack = self.channel.pendingAck() { await self.publish(ack) }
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

    private func publish(_ message: Message) async {
        guard isConnected() else { return }
        let frame = message.encode()
        do {
            if frame.count <= config.maxChunkBytes {
                try await config.transport.publish(sendTopic, frame)
            } else {
                for piece in try Chunk.split(frame, maxChunkBytes: config.maxChunkBytes) {
                    try await config.transport.publish(sendTopic, piece)
                }
            }
        } catch {
            // The frame stays in the replay buffer and goes out after the next hello.
        }
    }

    private func handle(_ payload: Data) async {
        guard let frame = unchunk(payload), let message = try? Message.decode(frame) else { return }
        let received = channel.receive(message)
        for bytes in received.payloads { onData?(bytes) }
        for control in received.control { onControl?(control) }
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
