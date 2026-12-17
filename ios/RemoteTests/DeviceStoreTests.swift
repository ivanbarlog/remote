import RemoteCore
import XCTest
@testable import Remote

private final class MemoryStorage: DeviceStorage {
    var devices: [Device] = []
    var secrets: [String: Data] = [:]
    func loadDevices() throws -> [Device] { devices }
    func saveDevices(_ devices: [Device]) throws { self.devices = devices }
    func secret(_ name: String) throws -> Data? { secrets[name] }
    func setSecret(_ name: String, _ value: Data?) throws { secrets[name] = value }
}

@MainActor
final class DeviceStoreTests: XCTestCase {
    private let code = PairingCode(
        host: "h.iot.eu-central-1.amazonaws.com", authorizer: "remote-authorizer", deviceID: "mac1",
        agentKey: Data(repeating: 1, count: 32), secret: Data(repeating: 2, count: 32),
        pairingURL: URL(string: "https://pairing.example/"))

    func testAddKeepsTokenAndSecretUntilPaired() throws {
        let storage = MemoryStorage()
        let store = DeviceStore(storage: storage)
        try store.add(code: code, token: "iot-token", sessionID: "main")
        let device = try XCTUnwrap(store.devices.first)
        XCTAssertFalse(device.paired)
        XCTAssertEqual(store.token(for: device), "iot-token")
        XCTAssertEqual(store.pendingSecret(for: device), code.secret)

        store.markPaired("mac1")
        let paired = try XCTUnwrap(store.devices.first)
        XCTAssertTrue(paired.paired)
        XCTAssertNil(store.pendingSecret(for: paired))
        XCTAssertNil(storage.secrets["secret-mac1"], "the single-use secret is deleted")
        XCTAssertEqual(DeviceStore(storage: storage).devices, store.devices, "persisted")
    }

    func testPairingAgainReplacesTheDevice() throws {
        let store = DeviceStore(storage: MemoryStorage())
        try store.add(code: code, token: "one", sessionID: "main")
        store.markPaired("mac1")
        try store.add(code: code, token: "two", sessionID: "work")
        XCTAssertEqual(store.devices.count, 1)
        XCTAssertEqual(store.devices.first?.sessionID, "work")
        XCTAssertEqual(store.devices.first?.paired, false)
    }

    func testRemoveDeletesCredentials() throws {
        let storage = MemoryStorage()
        let store = DeviceStore(storage: storage)
        try store.add(code: code, token: "t", sessionID: "main")
        store.remove("mac1")
        XCTAssertTrue(store.devices.isEmpty)
        XCTAssertTrue(storage.secrets.isEmpty)
    }

    func testInvalidSessionIDIsIgnored() throws {
        let store = DeviceStore(storage: MemoryStorage())
        try store.add(code: code, token: "t", sessionID: "main")
        store.setSession("bad/id", for: "mac1")
        XCTAssertEqual(store.devices.first?.sessionID, "main")
    }
}

private struct FakePairingClient: PairingClient {
    var result: Result<String, Error>
    func offer(code: PairingCode, agentToken: String) async throws {}
    func redeem(code: PairingCode, phoneKey: Data) async throws -> String { try result.get() }
    func revoke(pairingURL: URL, agentToken: String, phoneKey: Data) async throws -> Int { 0 }
}

@MainActor
final class DeviceStorePairTests: XCTestCase {
    private let uri = PairingCode(
        host: "h", authorizer: "a", deviceID: "mac1", agentKey: Data(repeating: 1, count: 32),
        secret: Data(repeating: 2, count: 32), pairingURL: URL(string: "https://pairing.example/")).uri

    func testPairRedeemsAndStores() async throws {
        let store = DeviceStore(storage: MemoryStorage())
        let device = try await store.pair(uri: uri, sessionID: "main", client: FakePairingClient(result: .success("tok")), phoneKey: { NoiseKeyPair() })
        XCTAssertEqual(device.deviceID, "mac1")
        XCTAssertEqual(store.token(for: device), "tok")
    }

    func testCodeSessionWinsAndAKnownMacOnlyAddsTheSession() async throws {
        let store = DeviceStore(storage: MemoryStorage())
        let first = PairingCode(
            host: "h", authorizer: "a", deviceID: "mac1", agentKey: Data(repeating: 1, count: 32),
            secret: Data(repeating: 2, count: 32), pairingURL: URL(string: "https://pairing.example/"), sessionID: "web")
        let device = try await store.pair(uri: first.uri, sessionID: "main", client: FakePairingClient(result: .success("tok")), phoneKey: { NoiseKeyPair() })
        XCTAssertEqual(device.sessionID, "web")
        store.markPaired("mac1")

        var second = first
        second.sessionID = "api"
        second.secret = Data(repeating: 3, count: 32)
        let rejecting = FakePairingClient(result: .failure(PairingClientError.rejected(400)))
        let added = try await store.pair(uri: second.uri, sessionID: "main", client: rejecting, phoneKey: { NoiseKeyPair() })
        XCTAssertEqual(added.sessionID, "api", "no redeem for a Mac that is already paired")
        XCTAssertEqual(added.sessions, ["web", "api"])
        XCTAssertEqual(store.token(for: added), "tok")

        store.removeSession("api", for: "mac1")
        XCTAssertEqual(store.devices.first?.sessions, ["web"])
        XCTAssertEqual(store.devices.first?.sessionID, "web")
        store.removeSession("web", for: "mac1")
        XCTAssertEqual(store.devices.first?.sessions, ["web"], "the last session stays")
    }

    func testDevicesSavedBeforeSessionsStillLoad() throws {
        let old = #"[{"deviceID":"mac1","host":"h","authorizer":"a","agentKey":"AQ==","sessionID":"main","paired":true}]"#
        let devices = try JSONDecoder().decode([Device].self, from: Data(old.utf8))
        XCTAssertEqual(devices.first?.sessions, ["main"])
    }

    func testPairErrors() async {
        let store = DeviceStore(storage: MemoryStorage())
        let ok = FakePairingClient(result: .success("tok"))
        await assertPairing(store, uri: "nope", session: "main", client: ok, throws: .notACode)
        await assertPairing(store, uri: uri, session: "a/b", client: ok, throws: .badSession)
        await assertPairing(store, uri: uri, session: "main", client: FakePairingClient(result: .failure(PairingClientError.rejected(400))), throws: .usedOrExpired)
        XCTAssertTrue(store.devices.isEmpty)
    }

    private func assertPairing(_ store: DeviceStore, uri: String, session: String, client: PairingClient, throws expected: PairingError) async {
        do {
            _ = try await store.pair(uri: uri, sessionID: session, client: client, phoneKey: { NoiseKeyPair() })
            XCTFail("expected \(expected)")
        } catch {
            XCTAssertEqual(error as? PairingError, expected)
        }
    }
}
