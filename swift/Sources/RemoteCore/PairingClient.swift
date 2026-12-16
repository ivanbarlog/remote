import Foundation

import CryptoKit


/// Talks to the pairing service. `HTTPPairingClient` uses the Lambda Function URL. An MQTT implementation can
/// replace it without touching callers (docs/adr-007-pairing-transport.md).
public protocol PairingClient {
    /// Agent: registers the offer for `code`, authenticated with the agent's IoT token.
    func offer(code: PairingCode, agentToken: String) async throws
    /// Phone: redeems the offer in `code` once and returns the phone's IoT token.
    func redeem(code: PairingCode, phoneKey: Data) async throws -> String
    /// Agent: revokes every IoT token issued to `phoneKey`. Returns how many were revoked.
    func revoke(pairingURL: URL, agentToken: String, phoneKey: Data) async throws -> Int
}

public enum PairingClientError: Error, Equatable {
    case noPairingURL
    case rejected(Int)
    case badResponse
}

/// Keys the pairing service sees. They are derived from the QR secret with HMAC-SHA256, so the service cannot
/// recover the secret and complete the Noise pairing in the phone's place.
public enum PairingKeys {
    public static func redeemKey(secret: Data) -> String {
        let mac = HMAC<SHA256>.authenticationCode(for: Data("remote-redeem-v1".utf8), using: SymmetricKey(data: secret))
        return PairingCode.base64url(Data(mac))
    }

    /// SHA-256 hex of the UTF-8 redeem key, as the service stores it.
    public static func redeemKeyHash(secret: Data) -> String {
        SHA256.hash(data: Data(redeemKey(secret: secret).utf8)).map { String(format: "%02x", $0) }.joined()
    }
}

public final class HTTPPairingClient: PairingClient {
    private let session: URLSession

    public init(session: URLSession = .shared) { self.session = session }

    public func offer(code: PairingCode, agentToken: String) async throws {
        var request = try makeRequest(code: code, path: "offer", body: ["redeemKeyHash": PairingKeys.redeemKeyHash(secret: code.secret)])
        request.setValue("Bearer \(agentToken)", forHTTPHeaderField: "Authorization")
        _ = try await send(request, expect: 201)
    }

    public func redeem(code: PairingCode, phoneKey: Data) async throws -> String {
        let request = try makeRequest(code: code, path: "redeem", body: [
            "redeemKey": PairingKeys.redeemKey(secret: code.secret),
            "phoneKey": PairingCode.base64url(phoneKey),
        ])
        let data = try await send(request, expect: 200)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let token = object["token"] as? String, !token.isEmpty
        else { throw PairingClientError.badResponse }
        return token
    }

    public func revoke(pairingURL: URL, agentToken: String, phoneKey: Data) async throws -> Int {
        var request = try makeRequest(base: pairingURL, path: "revoke", body: ["phoneKey": PairingCode.base64url(phoneKey)])
        request.setValue("Bearer \(agentToken)", forHTTPHeaderField: "Authorization")
        let data = try await send(request, expect: 200)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any], let count = object["revoked"] as? Int else {
            throw PairingClientError.badResponse
        }
        return count
    }

    private func makeRequest(code: PairingCode, path: String, body: [String: String]) throws -> URLRequest {
        guard let base = code.pairingURL else { throw PairingClientError.noPairingURL }
        return try makeRequest(base: base, path: path, body: body)
    }

    private func makeRequest(base: URL, path: String, body: [String: String]) throws -> URLRequest {
        guard let url = URL(string: path, relativeTo: base) else { throw PairingClientError.noPairingURL }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    private func send(_ request: URLRequest, expect status: Int) async throws -> Data {
        let (data, response) = try await session.data(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == status else { throw PairingClientError.rejected(code) }
        return data
    }
}
