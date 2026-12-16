#if canImport(Network)
import Foundation
import Network

/// The peer closed the stream cleanly (EOF, no error) after the TLS handshake completed and the CONNECT was sent.
/// This is how IoT Core refuses a bad custom authorizer token. A failed handshake or a timeout never produces it.
public struct ClosedAfterConnect: Error, CustomStringConvertible, Sendable {
    public var description: String { "closed without CONNACK after TLS handshake and CONNECT" }
}

/// Raw TLS 443 with ALPN "mqtt" through NWConnection and NWProtocolTLS, then an MQTT CONNECT.
/// Apple only. Returns the CONNACK return code (0 means accepted).
@available(macOS 13.0, iOS 16.0, *)
public func runNetworkFramework(_ cfg: SpikeConfig, token: String? = nil) async throws -> UInt8 {
    let tls = NWProtocolTLS.Options()
    sec_protocol_options_add_tls_application_protocol(tls.securityProtocolOptions, "mqtt")
    let params = NWParameters(tls: tls, tcp: NWProtocolTCP.Options())
    let connection = NWConnection(host: NWEndpoint.Host(cfg.host), port: NWEndpoint.Port(rawValue: UInt16(cfg.port))!, using: params)
    let queue = DispatchQueue(label: "spike.nw")
    defer { connection.cancel() }

    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
        nonisolated(unsafe) var resumed = false
        connection.stateUpdateHandler = { state in
            guard !resumed else { return }
            switch state {
            case .ready: resumed = true; cont.resume()
            case .failed(let e): resumed = true; cont.resume(throwing: e)
            case .cancelled: resumed = true; cont.resume(throwing: SpikeError("cancelled"))
            default: break
            }
        }
        connection.start(queue: queue)
    }

    let packet = RawMQTT.connectPacket(clientID: cfg.clientID("nw"), username: cfg.username, password: token ?? cfg.token)
    try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
        connection.send(content: packet, completion: .contentProcessed { error in
            if let error { cont.resume(throwing: error) } else { cont.resume() }
        })
    }
    let data: Data = try await withCheckedThrowingContinuation { cont in
        connection.receive(minimumIncompleteLength: 4, maximumLength: 16) { data, _, _, error in
            if let error { cont.resume(throwing: error) }
            else if let data { cont.resume(returning: data) }
            else { cont.resume(throwing: ClosedAfterConnect()) }
        }
    }
    guard let code = RawMQTT.connackReturnCode(data) else { throw SpikeError("not a CONNACK") }
    return code
}
#endif
