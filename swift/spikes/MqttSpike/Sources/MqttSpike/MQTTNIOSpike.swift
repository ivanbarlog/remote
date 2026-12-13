import Foundation
@preconcurrency import MQTTNIO
import NIOCore
import NIOHTTP1
import NIOPosix
import NIOSSL

public enum MQTTNIOTransport: String, Sendable {
    /// TLS on 443 with ALPN "mqtt" via swift-nio-ssl.
    case tcpALPN
    /// WSS on 443, path /mqtt, authorizer selected by custom upgrade headers.
    case webSocket
    #if canImport(Network)
    /// TLS on 443 with ALPN "mqtt" via NIOTransportServices (Network.framework). Apple only.
    case tcpALPNTransportServices
    #endif
}

/// Runs connect, subscribe, publish, receive-own-message with mqtt-nio. Throws on any failure.
public func runMQTTNIO(_ cfg: SpikeConfig, transport: MQTTNIOTransport, token: String? = nil) async throws -> String {
    let client = makeMQTTNIOClient(cfg, transport: transport, token: token ?? cfg.token)
    do {
        try await client.connect()
        let topic = cfg.topic("mqttnio-\(transport.rawValue)")
        // MQTTPublishListener is not Sendable in 2.13.0, so bridge the callback API into an AsyncStream.
        let (messages, continuation) = AsyncStream.makeStream(of: (String, String).self)
        client.addPublishListener(named: "spike") { result in
            if case .success(let info) = result { continuation.yield((info.topicName, String(buffer: info.payload))) }
        }
        let sub = try await client.subscribe(to: [MQTTSubscribeInfo(topicFilter: topic, qos: .atLeastOnce)])
        guard sub.returnCodes.allSatisfy({ $0 != .failure }) else { throw SpikeError("subscribe denied") }
        let payload = "hello-\(UUID().uuidString)"
        try await client.publish(to: topic, payload: ByteBuffer(string: payload), qos: .atLeastOnce)
        let received = try await withTimeout(seconds: 8) { () -> String in
            for await (name, body) in messages where name == topic { return body }
            throw SpikeError("listener ended")
        }
        guard received == payload else { throw SpikeError("payload mismatch: \(received)") }
        try await client.disconnect()
        try await client.shutdown()
        return "\(transport.rawValue): connect, subscribe, publish, receive OK"
    } catch {
        try? await client.shutdown()
        throw error
    }
}

func makeMQTTNIOClient(_ cfg: SpikeConfig, transport: MQTTNIOTransport, token: String) -> MQTTClient {
    let id = cfg.clientID("nio")
    switch transport {
    case .tcpALPN:
        var tls = TLSConfiguration.makeClientConfiguration()
        tls.applicationProtocols = ["mqtt"]
        return MQTTClient(
            host: cfg.host, port: cfg.port, identifier: id,
            eventLoopGroupProvider: .shared(MultiThreadedEventLoopGroup.singleton),
            configuration: .init(connectTimeout: .seconds(10), userName: cfg.username, password: token,
                                 useSSL: true, tlsConfiguration: .niossl(tls))
        )
    case .webSocket:
        // Selection and token travel as headers on the upgrade request, so the MQTT username is unused.
        var headers = HTTPHeaders()
        headers.add(name: "x-amz-customauthorizer-name", value: cfg.authorizer)
        headers.add(name: "x-remote-token", value: token)
        return MQTTClient(
            host: cfg.host, port: cfg.port, identifier: id,
            eventLoopGroupProvider: .shared(MultiThreadedEventLoopGroup.singleton),
            configuration: .init(
                connectTimeout: .seconds(10), useSSL: true,
                webSocketConfiguration: .init(urlPath: "/mqtt", initialRequestHeaders: headers)
            )
        )
    #if canImport(Network)
    case .tcpALPNTransportServices:
        return MQTTClient(
            host: cfg.host, port: cfg.port, identifier: id,
            eventLoopGroupProvider: .createNew,
            configuration: .init(connectTimeout: .seconds(10), userName: cfg.username, password: token,
                                 useSSL: true, tlsConfiguration: .ts(TSTLSConfiguration(applicationProtocols: ["mqtt"])))
        )
    #endif
    }
}

/// Returns true only when the broker refused the connection (the expected result for a bad token).
/// Timeouts, DNS and TLS failures count as not refused.
public func mqttNIORefuses(_ cfg: SpikeConfig, transport: MQTTNIOTransport, token: String) async -> Bool {
    if case .refused = await mqttNIOConnectOutcome(cfg, transport: transport, token: token) { return true }
    return false
}

public enum ConnectOutcome: Sendable {
    case accepted
    /// The broker closed the connection (`MQTTError.serverClosedConnection`), which is how IoT reports a denied authorizer.
    case refused
    /// Any other failure, such as a timeout, DNS or TLS error. Proves nothing about the authorizer.
    case otherError(String)
}

public func mqttNIOConnectOutcome(_ cfg: SpikeConfig, transport: MQTTNIOTransport, token: String) async -> ConnectOutcome {
    let client = makeMQTTNIOClient(cfg, transport: transport, token: token)
    defer { Task { try? await client.shutdown() } }
    do {
        _ = try await withTimeout(seconds: 12) { try await client.connect() }
        return .accepted
    } catch let error as MQTTError {
        if case .serverClosedConnection = error { return .refused }
        return .otherError("\(error)")
    } catch {
        return .otherError("\(error)")
    }
}

func withTimeout<T: Sendable>(seconds: Double, _ body: @escaping @Sendable () async throws -> T) async throws -> T {
    try await withThrowingTaskGroup(of: T.self) { group in
        group.addTask { try await body() }
        group.addTask {
            try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            throw SpikeError("timeout after \(seconds)s")
        }
        defer { group.cancelAll() }
        return try await group.next()!
    }
}
