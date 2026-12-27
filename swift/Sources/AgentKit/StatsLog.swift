// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import Foundation
import RemoteCore

/// Daily traffic totals per session, kept on this Mac only: `<state>/stats/<device>-<session>-<yyyy-MM-dd>.json`.
/// The agent adds what happened since its last write once a minute and on exit. `remote-agent stats` reads them.
public struct StatsLog {
    public let directory: URL
    public let deviceID: String
    public let sessionID: String

    public init(stateDirectory: URL, deviceID: String, sessionID: String) {
        directory = stateDirectory.appendingPathComponent("stats")
        self.deviceID = deviceID
        self.sessionID = sessionID
    }

    /// Adds `delta` to the day's file (local time).
    public func add(_ delta: LinkStats, on date: Date = Date()) throws {
        guard delta != LinkStats() else { return }
        let url = file(for: date)
        let total = (try? Self.read(url)).map { $0 + delta } ?? delta
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(total).write(to: url, options: .atomic)
    }

    public func file(for date: Date) -> URL {
        directory.appendingPathComponent("\(deviceID)-\(sessionID)-\(Self.day(date)).json")
    }

    /// Every day file in `directory` for `deviceID`: session, day and totals.
    public static func all(stateDirectory: URL, deviceID: String) -> [(session: String, day: String, stats: LinkStats)] {
        let directory = stateDirectory.appendingPathComponent("stats")
        let names = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
        let prefix = "\(deviceID)-"
        return names.filter { $0.hasPrefix(prefix) && $0.hasSuffix(".json") }.sorted().compactMap { name in
            let stem = name.dropFirst(prefix.count).dropLast(".json".count)
            // The day is the last 10 characters (yyyy-MM-dd); the session is what is left before its dash.
            guard stem.count > 11 else { return nil }
            let day = String(stem.suffix(10))
            let session = String(stem.dropLast(11))
            guard let stats = try? read(directory.appendingPathComponent(name)) else { return nil }
            return (session, day, stats)
        }
    }

    public static func day(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    static func read(_ url: URL) throws -> LinkStats {
        try JSONDecoder().decode(LinkStats.self, from: Data(contentsOf: url))
    }
}
#endif
