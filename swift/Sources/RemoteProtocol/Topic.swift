import Foundation

/// Topic scheme `<scope>/<group>/<channel>`, mirrors Go `pkg/topic`.
public enum Topic {
    public static let maxBytes = 256
    public static let maxLevels = 8

    public enum Failure: Error, Equatable {
        case invalidID, invalidChannel, tooLong, tooDeep
    }

    private static let idChars = CharacterSet(charactersIn:
        "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-")

    /// `[A-Za-z0-9_-]{1,128}`
    public static func isSafeID(_ value: String) -> Bool {
        let scalars = value.unicodeScalars
        return (1...128).contains(scalars.count) && scalars.allSatisfy { idChars.contains($0) }
    }

    /// 1-6 levels of safe segments separated by `/`.
    public static func isChannel(_ value: String) -> Bool {
        let parts = value.split(separator: "/", omittingEmptySubsequences: false)
        return (1...6).contains(parts.count) && parts.allSatisfy { part in
            !part.isEmpty && part.unicodeScalars.allSatisfy { idChars.contains($0) }
        }
    }

    public static func build(scope: String, group: String, channel: String) throws -> String {
        guard isSafeID(scope), isSafeID(group) else { throw Failure.invalidID }
        guard isChannel(channel) else { throw Failure.invalidChannel }
        let topic = "\(scope)/\(group)/\(channel)"
        guard topic.utf8.count < maxBytes else { throw Failure.tooLong }
        guard topic.split(separator: "/").count <= maxLevels else { throw Failure.tooDeep }
        return topic
    }
}
