import Foundation

/// What the agent's QR code carries: `remote://pair?v=1&host=…&auth=…&device=…&key=…&secret=…`.
/// Keys and secret are base64url without padding. The IoT token is not in the code: the phone gets it
/// with the pairing exchange (M4 infra) or, until then, out of band.
public struct PairingCode: Equatable {
    public static let version = 1

    public var host: String
    public var authorizer: String
    public var deviceID: String
    public var agentKey: Data
    public var secret: Data

    public init(host: String, authorizer: String, deviceID: String, agentKey: Data, secret: Data) {
        self.host = host
        self.authorizer = authorizer
        self.deviceID = deviceID
        self.agentKey = agentKey
        self.secret = secret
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
        ]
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
        self.init(host: host, authorizer: authorizer, deviceID: deviceID, agentKey: key, secret: secret)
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
