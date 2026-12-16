import Foundation
@preconcurrency import MQTTNIO
import NIOCore
#if canImport(Network)
import NIOTransportServices
#else
import NIOPosix
import NIOSSL
#endif

/// Where and how to reach the IoT Core data endpoint.
public struct MqttEndpoint {
    public var host: String
    public var port: Int
    /// Name of the IoT custom authorizer, sent in the MQTT username as `x-amz-customauthorizer-name`.
    public var authorizer: String
    /// Returns the authorizer token, sent as the MQTT password. Called on every connect attempt.
    public var token: () async throws -> String
    /// Publish QoS. 0 keeps keystrokes cheap, and `ReliableChannel` repairs losses. 1 waits for PUBACK.
    public var publishQoS: MQTTQoS
    public var connectTimeout: TimeInterval

    public init(
        host: String,
        port: Int = 443,
        authorizer: String,
        token: @escaping () async throws -> String,
        publishQoS: MQTTQoS = .atMostOnce,
        connectTimeout: TimeInterval = 10
    ) {
        self.host = host
        self.port = port
        self.authorizer = authorizer
        self.token = token
        self.publishQoS = publishQoS
        self.connectTimeout = connectTimeout
    }
}

/// `Transport` over MQTT 3.1.1 with mqtt-nio: TLS on port 443 with ALPN `mqtt`, authenticated by an IoT
/// custom authorizer (username `remote?x-amz-customauthorizer-name=<name>`, password = token).
///
/// A new `MQTTClient` is created for every `connect`, so each attempt has its own client id and sockets.
/// A bad token shows up as `MQTTError.serverClosedConnection` because IoT sends no CONNACK.
public final class MqttTransport: Transport {
    private let endpoint: MqttEndpoint
    private let lock = NSLock()
    private var client: MQTTClient?
    private var generation = 0
    private var onMessage: ((String, Data) -> Void)?
    private var onLost: ((Error) -> Void)?

    public init(endpoint: MqttEndpoint) { self.endpoint = endpoint }

    public func setOnMessage(_ handler: @escaping (String, Data) -> Void) {
        lock.lock(); onMessage = handler; lock.unlock()
    }

    public func setOnConnectionLost(_ handler: @escaping (Error) -> Void) {
        lock.lock(); onLost = handler; lock.unlock()
    }

    public func connect(clientID: String, keepAlive: TimeInterval) async throws {
        await closeCurrent()
        let token = try await endpoint.token()
        let client = makeClient(clientID: clientID, keepAlive: keepAlive, token: token)
        let generation = install(client)
        client.addPublishListener(named: "transport") { [weak self] result in
            guard case .success(let info) = result else { return }
            self?.deliver(generation: generation, topic: info.topicName, payload: Data(info.payload.readableBytesView))
        }
        do {
            _ = try await client.connect()
        } catch {
            await discard(client)
            throw error
        }
        client.addCloseListener(named: "transport") { [weak self] result in
            switch result {
            case .failure(let error): self?.lost(generation: generation, error: error)
            case .success: self?.lost(generation: generation, error: TransportError.notConnected)
            }
        }
    }

    public func subscribe(_ topic: String) async throws {
        let client = try current()
        let result = try await client.subscribe(to: [MQTTSubscribeInfo(topicFilter: topic, qos: .atMostOnce)])
        guard result.returnCodes.allSatisfy({ $0 != .failure }) else { throw MqttTransportError.subscribeDenied(topic) }
    }

    public func unsubscribe(_ topic: String) async throws {
        try await current().unsubscribe(from: [topic])
    }

    public func publish(_ topic: String, _ payload: Data) async throws {
        try await current().publish(to: topic, payload: ByteBuffer(data: payload), qos: endpoint.publishQoS)
    }

    public func disconnect() async {
        await closeCurrent()
    }

    /// Closes the socket without telling the session, like a network failure. For tests.
    func dropConnectionForTesting() async {
        try? await current().disconnect()
    }

    private func makeClient(clientID: String, keepAlive: TimeInterval, token: String) -> MQTTClient {
        let configuration = MQTTClient.Configuration(
            keepAliveInterval: .seconds(Int64(keepAlive)),
            connectTimeout: .seconds(Int64(endpoint.connectTimeout)),
            userName: "remote?x-amz-customauthorizer-name=\(endpoint.authorizer)",
            password: token,
            useSSL: true,
            tlsConfiguration: MqttTransport.tlsConfiguration())
        return MQTTClient(
            host: endpoint.host, port: endpoint.port, identifier: clientID,
            eventLoopGroupProvider: MqttTransport.eventLoopGroupProvider(),
            configuration: configuration)
    }

    #if canImport(Network)
    private static func tlsConfiguration() -> MQTTClient.TLSConfigurationType {
        .ts(TSTLSConfiguration(applicationProtocols: ["mqtt"]))
    }

    private static func eventLoopGroupProvider() -> NIOEventLoopGroupProvider {
        .shared(NIOTSEventLoopGroup.singleton)
    }
    #else
    private static func tlsConfiguration() -> MQTTClient.TLSConfigurationType {
        var tls = TLSConfiguration.makeClientConfiguration()
        tls.applicationProtocols = ["mqtt"]
        return .niossl(tls)
    }

    private static func eventLoopGroupProvider() -> NIOEventLoopGroupProvider {
        .shared(MultiThreadedEventLoopGroup.singleton)
    }
    #endif

    private func install(_ client: MQTTClient) -> Int {
        lock.lock(); defer { lock.unlock() }
        generation += 1
        self.client = client
        return generation
    }

    private func current() throws -> MQTTClient {
        lock.lock(); defer { lock.unlock() }
        guard let client else { throw TransportError.notConnected }
        return client
    }

    private func takeClient() -> MQTTClient? {
        lock.lock(); defer { lock.unlock() }
        let taken = client
        client = nil
        generation += 1
        return taken
    }

    private func closeCurrent() async {
        guard let client = takeClient() else { return }
        await discard(client)
    }

    private func discard(_ client: MQTTClient) async {
        try? await client.disconnect()
        try? await client.shutdown()
    }

    private func deliver(generation: Int, topic: String, payload: Data) {
        lock.lock()
        let handler = self.generation == generation ? onMessage : nil
        lock.unlock()
        handler?(topic, payload)
    }

    private func lost(generation: Int, error: Error) {
        lock.lock()
        let isCurrent = self.generation == generation
        let handler = isCurrent ? onLost : nil
        let dead = isCurrent ? client : nil
        if isCurrent { client = nil; self.generation += 1 }
        lock.unlock()
        // mqtt-nio traps if a client is released without shutdown.
        if let dead { Task { try? await dead.shutdown() } }
        handler?(error)
    }
}

public enum MqttTransportError: Error, Equatable {
    case subscribeDenied(String)
}
