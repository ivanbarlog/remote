import Foundation

/// What the agent's QR code carries: `remote://pair?v=1&host=…&auth=…&device=…&key=…&secret=…[&pairing=…][&session=…]`.
/// Keys and secret are base64url without padding. The IoT token is not in the code. The phone redeems one
/// at `pairing` (an https URL) with a key derived from the secret. Without `pairing` it needs the token out of band.
public struct PairingCode: Equatable {
    public static let version = 1

    public var host: String
    public var authorizer: String
    public var deviceID: String
    public var agentKey: Data
    public var secret: Data
    /// Base URL of the pairing service, ending in `/`.
    public var pairingURL: URL?
    /// The session the phone should open. Optional: without it the phone asks.
    public var sessionID: String?

    public init(host: String, authorizer: String, deviceID: String, agentKey: Data, secret: Data, pairingURL: URL? = nil,
                sessionID: String? = nil) {
        self.host = host
        self.authorizer = authorizer
        self.deviceID = deviceID
        self.agentKey = agentKey
        self.secret = secret
        self.pairingURL = pairingURL
        self.sessionID = sessionID
    }

    public enum Failure: Error, Equatable { case malformed }

    public var uri: String {
        var components = URLComponents()
        components.scheme = "remote"
        components.host = "pair"
        components.queryItems = [
            URLQueryItem(name: "v", value: String(PairingCode.version)),
            URLQueryItem(name: "host", value: host),
            URLQueryItem(name: "auth", value: authorizer),
            URLQueryItem(name: "device", value: deviceID),
            URLQueryItem(name: "key", value: PairingCode.base64url(agentKey)),
            URLQueryItem(name: "secret", value: PairingCode.base64url(secret)),
        ] + (pairingURL.map { [URLQueryItem(name: "pairing", value: $0.absoluteString)] } ?? [])
            + (sessionID.map { [URLQueryItem(name: "session", value: $0)] } ?? [])
        return components.string ?? ""
    }

    public init(uri: String) throws {
        guard let components = URLComponents(string: uri), components.scheme == "remote", components.host == "pair" else {
            throw Failure.malformed
        }
        var values: [String: String] = [:]
        for item in components.queryItems ?? [] { values[item.name] = item.value }
        guard values["v"] == String(PairingCode.version),
              let host = values["host"], !host.isEmpty,
              let authorizer = values["auth"], Topic.isSafeID(authorizer),
              let deviceID = values["device"], Topic.isSafeID(deviceID),
              let key = values["key"].flatMap(PairingCode.fromBase64url), key.count == 32,
              let secret = values["secret"].flatMap(PairingCode.fromBase64url), secret.count == 32
        else { throw Failure.malformed }
        var pairingURL: URL?
        if let raw = values["pairing"] {
            guard let url = URL(string: raw), url.scheme == "https", url.host != nil else { throw Failure.malformed }
            pairingURL = url
        }
        let sessionID = values["session"]
        if let sessionID, !Topic.isSafeID(sessionID) { throw Failure.malformed }
        self.init(host: host, authorizer: authorizer, deviceID: deviceID, agentKey: key, secret: secret, pairingURL: pairingURL,
                  sessionID: sessionID)
    }

    static func base64url(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    static func fromBase64url(_ text: String) -> Data? {
        var base64 = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while base64.count % 4 != 0 { base64 += "=" }
        return Data(base64Encoded: base64)
    }
}
