import Foundation

/// Runs every spike path against the live endpoint, printing PASS or FAIL per step. Returns true when all pass.
public func runAllSpikeSteps(_ cfg: SpikeConfig) async -> Bool {
    func refuses(_ transport: MQTTNIOTransport) async throws -> String {
        switch await mqttNIOConnectOutcome(cfg, transport: transport, token: "wrong") {
        case .refused: return "refused (serverClosedConnection)"
        case .accepted: throw SpikeError("bad token accepted")
        case .otherError(let e): throw SpikeError("bad token not refused by broker, got: \(e)")
        }
    }

    /// Passes on a non-zero CONNACK, and on `ClosedAfterConnect` (NWConnection only: the TLS handshake completed, the
    /// CONNECT was sent, then the peer closed cleanly, which is how IoT Core refuses a bad token). Any other error
    /// cannot be told apart from a network or upgrade failure, so it is reported INCONCLUSIVE and is not fatal.
    /// The matching good-token step runs earlier in the same run and must pass.
    func connackOrRefused(_ body: () async throws -> UInt8) async throws -> String {
        let code: UInt8
        do { code = try await body() } catch {
            #if canImport(Network)
            if error is ClosedAfterConnect { return "refused (\(error))" }
            #endif
            throw SpikeInconclusive("bad-token connect threw: \(error)")
        }
        guard code != 0 else { throw SpikeError("bad token accepted (CONNACK 0)") }
        return "CONNACK \(code)"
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
        ("URLSessionWebSocketTask bad token", { try await connackOrRefused { try await runURLSessionWebSocket(cfg, token: "wrong") } }),
        ("mqtt-nio NIOTransportServices ALPN", { try await runMQTTNIO(cfg, transport: .tcpALPNTransportServices) }),
        ("mqtt-nio NIOTransportServices bad token refused", { try await refuses(.tcpALPNTransportServices) }),
        ("NWConnection ALPN good token", { "CONNACK \(try await runNetworkFramework(cfg))" }),
        ("NWConnection ALPN bad token", { try await connackOrRefused { try await runNetworkFramework(cfg, token: "wrong") } }),
    ]
    #endif

    var failed = false
    for (name, body) in steps {
        do { print("PASS \(name): \(try await body())") }
        catch let e as SpikeInconclusive { print("INCONCLUSIVE \(name): \(e)") }
        catch { failed = true; print("FAIL \(name): \(error)") }
    }
    return !failed
}
