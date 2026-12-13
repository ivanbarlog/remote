import Foundation

/// Runs every spike path against the live endpoint, printing PASS or FAIL per step. Returns true when all pass.
public func runAllSpikeSteps(_ cfg: SpikeConfig) async -> Bool {
    func refuses(_ transport: MQTTNIOTransport) async throws -> String {
        guard let reason = await mqttNIORefusal(cfg, transport: transport, token: "wrong") else { throw SpikeError("bad token accepted") }
        return "refused (\(reason))"
    }

    func connackOrRefused(_ body: () async throws -> UInt8) async -> String {
        do { return "CONNACK \(try await body())" } catch { return "refused (\(error))" }
    }

    var steps: [(String, () async throws -> String)] = [
        ("mqtt-nio tcp ALPN good token", { try await runMQTTNIO(cfg, transport: .tcpALPN) }),
        ("mqtt-nio tcp ALPN bad token refused", { try await refuses(.tcpALPN) }),
        ("mqtt-nio websocket good token", { try await runMQTTNIO(cfg, transport: .webSocket) }),
        ("mqtt-nio websocket bad token refused", { try await refuses(.webSocket) }),
    ]
    #if canImport(Network)
    steps += [
        ("URLSessionWebSocketTask good token", { "CONNACK \(try await runURLSessionWebSocket(cfg))" }),
        ("URLSessionWebSocketTask bad token", { await connackOrRefused { try await runURLSessionWebSocket(cfg, token: "wrong") } }),
        ("mqtt-nio NIOTransportServices ALPN", { try await runMQTTNIO(cfg, transport: .tcpALPNTransportServices) }),
        ("mqtt-nio NIOTransportServices bad token refused", { try await refuses(.tcpALPNTransportServices) }),
        ("NWConnection ALPN good token", { "CONNACK \(try await runNetworkFramework(cfg))" }),
        ("NWConnection ALPN bad token", { await connackOrRefused { try await runNetworkFramework(cfg, token: "wrong") } }),
    ]
    #endif

    var failed = false
    for (name, body) in steps {
        do { print("PASS \(name): \(try await body())") } catch { failed = true; print("FAIL \(name): \(error)") }
    }
    return !failed
}
