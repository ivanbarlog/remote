import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Opens wss://host/mqtt with custom upgrade headers through URLSessionWebSocketTask and performs an MQTT CONNECT.
/// Returns the CONNACK return code (0 means accepted). Throws when the upgrade or the exchange fails.
public func runURLSessionWebSocket(_ cfg: SpikeConfig, token: String? = nil) async throws -> UInt8 {
    var request = URLRequest(url: URL(string: "wss://\(cfg.host):\(cfg.port)/mqtt")!)
    request.setValue("mqtt", forHTTPHeaderField: "Sec-WebSocket-Protocol")
    request.setValue(cfg.authorizer, forHTTPHeaderField: "x-amz-customauthorizer-name")
    request.setValue(token ?? cfg.token, forHTTPHeaderField: "x-remote-token")
    let session = URLSession(configuration: .ephemeral)
    let task = session.webSocketTask(with: request)
    task.resume()
    defer { task.cancel(with: .normalClosure, reason: nil); session.invalidateAndCancel() }
    let packet = RawMQTT.connectPacket(clientID: cfg.clientID("urlsession"), username: nil, password: nil)
    try await task.send(.data(packet))
    let message = try await withTimeout(seconds: 12) { try await task.receive() }
    switch message {
    case .data(let data):
        guard let code = RawMQTT.connackReturnCode(data) else { throw SpikeError("not a CONNACK: \(data.count) bytes") }
        return code
    case .string(let s):
        throw SpikeError("unexpected text frame: \(s)")
    @unknown default:
        throw SpikeError("unknown message")
    }
}
