import Foundation
import Observation

/// A folder served to the phone: one tmux session started in it, kept alive by a launchd service.
struct Folder: Codable, Identifiable, Equatable {
    var path: String
    var sessionID: String
    var id: String { sessionID }
    var name: String { URL(fileURLWithPath: path).lastPathComponent }
}

/// A one-time pairing code for one folder's session.
struct PairingOffer: Equatable {
    var uri: String
    var expiresAt: Date
    var sessionID: String
}

/// State of the menu bar app. Folders are saved in UserDefaults. Everything else (settings, token, paired phones)
/// belongs to remote-agent, in its state directory and the Keychain.
@MainActor
@Observable
final class MacModel {
    private(set) var deviceID: String?
    private(set) var folders: [Folder] = []
    private(set) var offer: PairingOffer?
    private(set) var pairedPhones = 0
    /// Set when a phone paired while the code was shown.
    private(set) var justPaired = false
    private(set) var working = false
    var error: String?
    let agent: AgentCLI?

    private var refreshTask: Task<Void, Never>?
    private let defaults = UserDefaults.standard

    init() {
        agent = AgentCLI.find().map(AgentCLI.init)
        deviceID = Self.configuredDevices().first
        if let data = defaults.data(forKey: "folders"), let saved = try? JSONDecoder().decode([Folder].self, from: data) {
            folders = saved
        }
        pairedPhones = phoneCount()
    }

    static var stateDirectory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/remote")
    }

    /// Devices that `remote-agent login` saved settings for.
    static func configuredDevices() -> [String] {
        let files = (try? FileManager.default.contentsOfDirectory(atPath: stateDirectory.path)) ?? []
        return files.filter { $0.hasSuffix("-config.json") }.map { String($0.dropLast("-config.json".count)) }.sorted()
    }

    /// `remote-agent login`: settings into the state directory, the token into the Keychain.
    func login(deviceID: String, endpoint: String, authorizer: String, pairingURL: String, token: String) async {
        guard let agent else { return }
        await perform {
            var arguments = ["login", "--device-id", deviceID, "--endpoint", endpoint, "--authorizer", authorizer]
            if !pairingURL.isEmpty { arguments += ["--pairing-url", pairingURL] }
            try await agent.run(arguments, environment: ["REMOTE_TOKEN": token])
            self.deviceID = deviceID
            self.pairedPhones = self.phoneCount()
        }
    }

    /// Starts a session in `url` and shows its pairing code.
    func add(folder url: URL) async {
        guard let agent, let deviceID else { return }
        let path = url.standardizedFileURL.path
        if let existing = folders.first(where: { $0.path == path }) {
            await showCode(for: existing)
            return
        }
        let folder = Folder(path: path, sessionID: Self.sessionID(for: url, taken: Set(folders.map(\.sessionID))))
        await perform {
            try await agent.run(["service", "install", "--device-id", deviceID, "--session", folder.sessionID, "--cwd", path])
            self.folders.append(folder)
            self.save()
        }
        if error == nil { await showCode(for: folder) }
    }

    /// Stops the folder's service and ends its tmux session (the shell and whatever runs in it).
    func remove(_ folder: Folder) async {
        guard let agent, let deviceID else { return }
        await perform {
            try await agent.run(["service", "uninstall", "--device-id", deviceID, "--session", folder.sessionID, "--end"])
            self.folders.removeAll { $0 == folder }
            if self.offer?.sessionID == folder.sessionID { self.hideCode() }
            self.save()
        }
    }

    /// Shows a code for the folder's session and replaces it before it expires, until `hideCode()`.
    func showCode(for folder: Folder) async {
        hideCode()
        justPaired = false
        let before = phoneCount()
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                guard let self, let offer = await self.makeOffer(sessionID: folder.sessionID) else { return }
                self.offer = offer
                // Watch for the phone while the code is valid. A fresh code comes 5 s before the old one expires.
                while !Task.isCancelled, Date() < offer.expiresAt.addingTimeInterval(-5) {
                    if self.phoneCount() > before {
                        self.pairedPhones = self.phoneCount()
                        self.justPaired = true
                        self.offer = nil
                        return
                    }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
        }
    }

    func hideCode() {
        refreshTask?.cancel()
        refreshTask = nil
        offer = nil
    }

    func dismissPaired() { justPaired = false }

    private func makeOffer(sessionID: String) async -> PairingOffer? {
        guard let agent, let deviceID else { return nil }
        do {
            let output = try await agent.run(["pair", "--device-id", deviceID, "--session", sessionID, "--json"])
            struct Reply: Decodable { let uri: String; let expiresAt: Date }
            let decoder = JSONDecoder()
            decoder.dateDecodingStrategy = .iso8601
            let reply = try decoder.decode(Reply.self, from: Data(output.utf8))
            return PairingOffer(uri: reply.uri, expiresAt: reply.expiresAt, sessionID: sessionID)
        } catch {
            self.error = "Cannot create a pairing code: \(error.localizedDescription)"
            return nil
        }
    }

    private func perform(_ body: () async throws -> Void) async {
        working = true
        defer { working = false }
        error = nil
        do { try await body() } catch { self.error = error.localizedDescription }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(folders) { defaults.set(data, forKey: "folders") }
    }

    /// Phones in remote-agent's allow list. The file changes when a phone completes pairing.
    private func phoneCount() -> Int {
        guard let deviceID else { return 0 }
        let url = Self.stateDirectory.appendingPathComponent("\(deviceID)-phones.json")
        guard let data = FileManager.default.contents(atPath: url.path),
              let object = try? JSONSerialization.jsonObject(with: data)
        else { return 0 }
        if let list = object as? [Any] { return list.count }
        return ((object as? [String: Any])?["phones"] as? [Any])?.count ?? 0
    }

    /// A session id from the folder name: letters, digits, - and _, unique among the folders.
    static func sessionID(for url: URL, taken: Set<String>) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let cleaned = String(url.lastPathComponent.map { allowed.contains($0) ? $0 : "-" }.prefix(60))
            .trimmingCharacters(in: CharacterSet(charactersIn: "-"))
        let base = cleaned.isEmpty ? "folder" : cleaned
        var candidate = base
        var number = 2
        while taken.contains(candidate) {
            candidate = "\(base)-\(number)"
            number += 1
        }
        return candidate
    }
}
