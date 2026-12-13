import Foundation

/// In-memory broker. Delivery is synchronous and supports the MQTT wildcards `+` and `#`.
/// Like AWS IoT Core, a second connection with the same client id drops the first.
public final class FakeBroker {
    private let lock = NSLock()
    fileprivate var clients: [String: FakeTransport] = [:]
    private var failConnects = 0

    public init() {}

    /// Makes the next `n` connect calls throw `TransportError.connectFailed`.
    public func failNextConnects(_ n: Int) {
        lock.lock(); failConnects = n; lock.unlock()
    }

    /// Returns an unconnected transport on this broker.
    public func makeClient() -> FakeTransport { FakeTransport(broker: self) }

    /// Simulates a network failure of the connection with the given client id.
    public func drop(clientID: String) {
        lock.lock(); let c = clients[clientID]; lock.unlock()
        c?.lose(TransportError.notConnected)
    }

    fileprivate func takeFailure() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if failConnects > 0 { failConnects -= 1; return true }
        return false
    }

    fileprivate func register(_ c: FakeTransport, id: String) -> FakeTransport? {
        lock.lock(); defer { lock.unlock() }
        let old = clients[id]
        clients[id] = c
        return old
    }

    fileprivate func unregister(_ c: FakeTransport, id: String) {
        lock.lock(); defer { lock.unlock() }
        if clients[id] === c { clients[id] = nil }
    }

    fileprivate func targets() -> [FakeTransport] {
        lock.lock(); defer { lock.unlock() }
        return Array(clients.values)
    }

    static func matches(filter: String, topic: String) -> Bool {
        let fp = filter.split(separator: "/", omittingEmptySubsequences: false)
        let tp = topic.split(separator: "/", omittingEmptySubsequences: false)
        for (i, p) in fp.enumerated() {
            if p == "#" { return true }
            if i >= tp.count || (p != "+" && p != tp[i]) { return false }
        }
        return fp.count == tp.count
    }
}

public final class FakeTransport: Transport {
    private let broker: FakeBroker
    private let lock = NSLock()
    private var id = ""
    private var connected = false
    private var subs: Set<String> = []
    private var onMessage: ((String, Data) -> Void)?
    private var onLost: ((Error) -> Void)?

    fileprivate init(broker: FakeBroker) { self.broker = broker }

    public var clientID: String { lock.lock(); defer { lock.unlock() }; return id }
    public var isConnected: Bool { lock.lock(); defer { lock.unlock() }; return connected }

    public func setOnMessage(_ handler: @escaping (String, Data) -> Void) {
        lock.lock(); onMessage = handler; lock.unlock()
    }

    public func setOnConnectionLost(_ handler: @escaping (Error) -> Void) {
        lock.lock(); onLost = handler; lock.unlock()
    }

    public func connect(clientID: String, keepAlive: TimeInterval) async throws {
        try Task.checkCancellation()
        if broker.takeFailure() { throw TransportError.connectFailed }
        let old = broker.register(self, id: clientID)
        if let old, old !== self { old.lose(TransportError.notConnected) }
        open(clientID)
    }

    public func subscribe(_ topic: String) async throws {
        try changeSubscription(topic, add: true)
    }

    public func unsubscribe(_ topic: String) async throws {
        try changeSubscription(topic, add: false)
    }

    public func publish(_ topic: String, _ payload: Data) async throws {
        guard isConnected else { throw TransportError.notConnected }
        for c in broker.targets() { c.deliver(topic, payload) }
    }

    public func disconnect() async {
        close()
    }

    // The lock helpers are synchronous because NSLock must not be held across an await.
    private func open(_ clientID: String) {
        lock.lock(); defer { lock.unlock() }
        id = clientID; connected = true; subs = []
    }

    private func changeSubscription(_ topic: String, add: Bool) throws {
        lock.lock(); defer { lock.unlock() }
        guard connected else { throw TransportError.notConnected }
        if add { subs.insert(topic) } else { subs.remove(topic) }
    }

    private func close() {
        lock.lock(); let was = connected; let cid = id; connected = false; lock.unlock()
        if was { broker.unregister(self, id: cid) }
    }

    private func deliver(_ topic: String, _ payload: Data) {
        lock.lock()
        let match = subs.contains { FakeBroker.matches(filter: $0, topic: topic) }
        let handler = onMessage
        lock.unlock()
        if match { handler?(topic, payload) }
    }

    fileprivate func lose(_ error: Error) {
        lock.lock(); let was = connected; let cid = id; let handler = onLost; connected = false; lock.unlock()
        broker.unregister(self, id: cid)
        if was { handler?(error) }
    }
}
