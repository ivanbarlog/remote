import XCTest
@testable import RemoteCore

final class ChunkTests: XCTestCase {
    private func body(_ n: Int) -> Data { Data((0..<n).map { UInt8($0 % 251) }) }

    func testRoundTripOutOfOrderWithDuplicates() throws {
        let b = body(10_000)
        var parts = try Chunk.split(b, maxChunkBytes: 1_000)
        XCTAssertGreaterThan(parts.count, 1)
        XCTAssertTrue(parts.allSatisfy { $0.count <= 1_000 })
        parts.reverse()
        var r = Chunk.Reassembler()
        var got: Data?
        for p in parts {
            if let done = try r.add(p) { got = done }
            if got == nil { XCTAssertNil(try r.add(p), "duplicate chunk is ignored") }
        }
        XCTAssertEqual(got, b)
        XCTAssertEqual(r.pending, 0)
        XCTAssertNil(try r.add(parts[0]), "chunks of a completed id are ignored")
    }

    func testEmptyBody() throws {
        let parts = try Chunk.split(Data())
        XCTAssertEqual(parts.count, 1)
        var r = Chunk.Reassembler()
        XCTAssertEqual(try r.add(parts[0]), Data())
    }

    func testSplitLimits() {
        XCTAssertThrowsError(try Chunk.split(body(10), maxChunkBytes: 10)) { XCTAssertEqual($0 as? Chunk.Failure, .tooSmall) }
        XCTAssertThrowsError(try Chunk.split(body(100_000), maxChunkBytes: 130)) { XCTAssertEqual($0 as? Chunk.Failure, .tooManyChunks) }
        XCTAssertThrowsError(try Chunk.split(body(1), id: "short"))
    }

    func testInconsistent() throws {
        let a = try Chunk.split(body(500), maxChunkBytes: 200, id: "sameid001")
        let b = try Chunk.split(body(600), maxChunkBytes: 200, id: "sameid001")
        var r = Chunk.Reassembler()
        _ = try r.add(a[0])
        XCTAssertThrowsError(try r.add(b[1])) { XCTAssertEqual($0 as? Chunk.Failure, .inconsistent) }
        XCTAssertEqual(r.pending, 0)
    }

    func testTooManyAssemblies() throws {
        var r = Chunk.Reassembler()
        for i in 0..<Chunk.maxAssemblies {
            _ = try r.add(Chunk.split(body(500), maxChunkBytes: 200, id: "assembly\(i)")[0])
        }
        XCTAssertThrowsError(try r.add(Chunk.split(body(500), maxChunkBytes: 200, id: "overflow1")[0])) {
            XCTAssertEqual($0 as? Chunk.Failure, .tooManyActive)
        }
    }

    func testDataLongerThanDeclared() throws {
        let e = #"{"$rt":1,"id":"liar0001","seq":0,"total":2,"len":1,"data":"AAAA"}"#
        XCTAssertThrowsError(try Chunk.parse(Data(e.utf8)))
    }

    func testTimeout() throws {
        var t = Date(timeIntervalSince1970: 0)
        var r = Chunk.Reassembler(now: { t })
        _ = try r.add(Chunk.split(body(500), maxChunkBytes: 200, id: "slowpoke1")[0])
        XCTAssertEqual(r.pending, 1)
        t = t.addingTimeInterval(31)
        _ = try r.add(Chunk.split(body(10), id: "other0001")[0])
        XCTAssertEqual(r.pending, 0)
    }

    func testMalformed() {
        for s in ["", "{}", #"{"$rt":2,"id":"abcdefgh","seq":0,"total":1,"len":0,"data":""}"#,
                  #"{"$rt":1,"id":"abcdefgh","seq":1,"total":1,"len":0,"data":""}"#,
                  #"{"$rt":1,"id":"abcdefgh","seq":0,"total":1,"len":0,"data":"!!"}"#] {
            XCTAssertThrowsError(try Chunk.parse(Data(s.utf8)), s)
        }
    }
}
