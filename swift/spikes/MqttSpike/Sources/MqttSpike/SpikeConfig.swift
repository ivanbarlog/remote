import Foundation

/// Connection parameters for the deployed spike authorizer. Values come from the environment so no token is committed.
public struct SpikeConfig: Sendable {
    public var host: String
    public var port: Int
    public var token: String
    public var authorizer: String
    public var deviceID: String

    public init(host: String, port: Int = 443, token: String, authorizer: String, deviceID: String) {
        self.host = host
        self.port = port
        self.token = token
        self.authorizer = authorizer
        self.deviceID = deviceID
    }

    /// Returns nil when `REMOTE_IOT_SPIKE_TOKEN` is unset, which makes live tests skip.
    public static func fromEnvironment(_ env: [String: String] = ProcessInfo.processInfo.environment) -> SpikeConfig? {
        guard let token = env["REMOTE_IOT_SPIKE_TOKEN"], !token.isEmpty else { return nil }
        return SpikeConfig(
            host: env["REMOTE_IOT_SPIKE_HOST"] ?? "a14g35njrk5yfg-ats.iot.eu-central-1.amazonaws.com",
            token: token,
            authorizer: env["REMOTE_IOT_SPIKE_AUTHORIZER"] ?? "remote-spike-authorizer",
            deviceID: env["REMOTE_IOT_SPIKE_DEVICE"] ?? "spike-device"
        )
    }

    /// Username carrying the authorizer name, needed because no default authorizer is set.
    public var username: String { "spike?x-amz-customauthorizer-name=\(authorizer)" }

    public func topic(_ leaf: String) -> String { "remote/\(deviceID)/\(leaf)" }

    /// Client ids must match [A-Za-z0-9_-]{1,128}.
    public func clientID(_ prefix: String) -> String {
        "\(prefix)-\(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12))"
    }
}

public struct SpikeError: Error, CustomStringConvertible, Sendable {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// A probe whose outcome cannot be told apart from a network failure. Reported, but does not fail the run.
public struct SpikeInconclusive: Error, CustomStringConvertible, Sendable {
    public let description: String
    public init(_ description: String) { self.description = description }
}
