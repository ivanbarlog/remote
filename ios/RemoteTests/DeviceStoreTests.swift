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
