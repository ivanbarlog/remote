import XCTest
@testable import RemoteCore

final class PairingCodeTests: XCTestCase {
    func testRoundTrip() throws {
        let code = PairingCode(host: "a1.iot.eu-central-1.amazonaws.com", authorizer: "remote-authorizer", deviceID: "mac1",
                               agentKey: Data((0..<32).map { UInt8($0) }), secret: Data(repeating: 0xFB, count: 32))
        XCTAssertTrue(code.uri.hasPrefix("remote://pair?v=1&"))
        XCTAssertFalse(code.uri.contains("="+"="))
        XCTAssertEqual(try PairingCode(uri: code.uri), code)
    }

    func testPairingURLRoundTripsAndMustBeHTTPS() throws {
        let url = URL(string: "https://abc.lambda-url.eu-central-1.on.aws/")!
        let code = PairingCode(host: "h", authorizer: "a", deviceID: "d", agentKey: Data(count: 32), secret: Data(count: 32), pairingURL: url)
        XCTAssertEqual(try PairingCode(uri: code.uri).pairingURL, url)
        let plain = code.uri.replacingOccurrences(of: "https", with: "http")
        XCTAssertThrowsError(try PairingCode(uri: plain))
    }

    func testSessionIsOptionalAndValidated() throws {
        let code = PairingCode(host: "h", authorizer: "a", deviceID: "d", agentKey: Data(count: 32), secret: Data(count: 32),
                               sessionID: "projects-remote")
        XCTAssertTrue(code.uri.contains("session=projects-remote"))
        XCTAssertEqual(try PairingCode(uri: code.uri).sessionID, "projects-remote")
        let without = PairingCode(host: "h", authorizer: "a", deviceID: "d", agentKey: Data(count: 32), secret: Data(count: 32))
        XCTAssertNil(try PairingCode(uri: without.uri).sessionID)
        XCTAssertThrowsError(try PairingCode(uri: without.uri + "&session=a/b"))
    }

    func testRedeemKeyIsDerivedAndHashedLikeTheServer() {
        let secret = Data(repeating: 0x42, count: 32)
        let key = PairingKeys.redeemKey(secret: secret)
        XCTAssertEqual(key.count, 43)
        XCTAssertNotEqual(key, PairingCode.base64url(secret), "the service must never see the Noise secret")
        XCTAssertEqual(PairingKeys.redeemKeyHash(secret: secret).count, 64)
        XCTAssertNotEqual(PairingKeys.redeemKey(secret: Data(repeating: 0x43, count: 32)), key)
    }

    func testRejectsMalformed() {
        let good = PairingCode(host: "h", authorizer: "a", deviceID: "d", agentKey: Data(count: 32), secret: Data(count: 32)).uri
        for bad in [
            "https://pair?v=1", good.replacingOccurrences(of: "v=1", with: "v=2"),
            good.replacingOccurrences(of: "device=d", with: "device=a/b"),
            "remote://pair?v=1&host=h&auth=a&device=d&key=AAAA&secret=AAAA",
        ] {
            XCTAssertThrowsError(try PairingCode(uri: bad), bad)
        }
    }

    func testFileKeyStoreIsStableAndPrivate() throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("key-\(UUID().uuidString)/agent.key")
        defer { try? FileManager.default.removeItem(at: url.deletingLastPathComponent()) }
        let first = try FileKeyStore(url: url).loadOrCreate()
        let second = try FileKeyStore(url: url).loadOrCreate()
        XCTAssertEqual(first.publicKey, second.publicKey)
        let attributes = try FileManager.default.attributesOfItem(atPath: url.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)
    }

    #if os(macOS)
    func testKeychainKeyStoreIsStableAndDeletable() throws {
        let store = KeychainKeyStore(service: "sk.barlog.remote.tests", account: "test-\(UUID().uuidString)")
        defer { try? store.delete() }
        let first: NoiseKeyPair
        do { first = try store.loadOrCreate() } catch KeyStoreError.keychain(let status) {
            throw XCTSkip("keychain unavailable in this environment (\(status))")
        }
        XCTAssertEqual(try store.loadOrCreate().publicKey, first.publicKey)
        try store.delete()
        XCTAssertNotEqual(try store.loadOrCreate().publicKey, first.publicKey)
    }

    func testKeychainItemWriteReadReplaceDelete() throws {
        let item = KeychainItem(service: "sk.barlog.remote.tests", account: "item-\(UUID().uuidString)")
        defer { try? item.delete() }
        do { try item.write(Data("one".utf8)) } catch KeyStoreError.keychain(let status) {
            throw XCTSkip("keychain unavailable in this environment (\(status))")
        }
        XCTAssertEqual(try item.read(), Data("one".utf8))
        try item.write(Data("two".utf8))
        XCTAssertEqual(try item.read(), Data("two".utf8))
        try item.delete()
        XCTAssertNil(try item.read())
    }
    #endif
}
