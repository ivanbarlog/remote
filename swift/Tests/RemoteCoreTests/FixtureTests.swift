import Foundation
import XCTest
@testable import RemoteCore

/// Checks ../testdata/protocol.json, the protocol spec any other implementation must also satisfy.
final class FixtureTests: XCTestCase {
    private func fixture() throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("testdata/protocol.json")
        let object = try JSONSerialization.jsonObject(with: Data(contentsOf: url))
        return try XCTUnwrap(object as? [String: Any])
    }

    private func data(hex: String) -> Data {
        var d = Data()
        var index = hex.startIndex
        while index < hex.endIndex {
            let next = hex.index(index, offsetBy: 2)
            d.append(UInt8(hex[index..<next], radix: 16)!)
            index = next
        }
        return d
    }

    func testFrames() throws {
        let frames = try XCTUnwrap(fixture()["frames"] as? [[String: Any]])
        XCTAssertFalse(frames.isEmpty)
        for f in frames {
            let name = f["name"] as! String
            let raw = data(hex: f["hex"] as! String)
            let json = try JSONSerialization.data(withJSONObject: f["json"]!)
            let fromBinary = try Message.decode(raw)
            let fromJSON = try Message.decodeJSON(json)
            XCTAssertEqual(fromBinary, fromJSON, name)
            XCTAssertEqual(fromJSON.encode(), raw, name)
            let expected = try JSONSerialization.jsonObject(with: json) as! NSDictionary
            let actual = try JSONSerialization.jsonObject(with: fromBinary.encodeJSON()) as! NSDictionary
            XCTAssertEqual(actual, expected, name)
        }
    }

    func testChunks() throws {
        let chunks = try XCTUnwrap(fixture()["chunks"] as? [[String: Any]])
        for c in chunks {
            var r = Chunk.Reassembler()
            var body: Data?
            for e in c["envelopes"] as! [String] {
                if let done = try r.add(Data(e.utf8)) { body = done }
            }
            XCTAssertEqual(body, data(hex: c["bodyHex"] as! String))
            // Splitting and reassembling our own envelopes yields the same body.
            var again = Chunk.Reassembler()
            var rebuilt: Data?
            for e in try Chunk.split(body!, maxChunkBytes: 120, id: "fixture0001") {
                if let done = try again.add(e) { rebuilt = done }
            }
            XCTAssertEqual(rebuilt, body)
        }
    }

    func testTopics() throws {
        let topics = try XCTUnwrap(fixture()["topics"] as? [String: Any])
        for t in topics["valid"] as! [[String: String]] {
            XCTAssertEqual(try Topic.build(scope: t["scope"]!, group: t["group"]!, channel: t["channel"]!), t["topic"])
        }
        for t in topics["invalid"] as! [[String: String]] {
            XCTAssertThrowsError(try Topic.build(scope: t["scope"]!, group: t["group"]!, channel: t["channel"]!))
        }
    }

    func testMalformed() {
        XCTAssertThrowsError(try Message.decode(Data([99, 0])))
        XCTAssertThrowsError(try Message.decode(Data([2])))
        XCTAssertThrowsError(try Chunk.parse(Data("{\"$rt\":2}".utf8)))
    }
}
