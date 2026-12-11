import XCTest
@testable import RemoteCore

final class MessageTests: XCTestCase {
    func testRoundTrip() throws {
        var hello = Message(kind: .hello)
        hello.version = Message.version
        hello.lastSeq = 300
        hello.caps = ["resize", "tmux"]
        var data = Message(kind: .data)
        data.seq = 1 << 40
        data.data = Data([0, 255, 10])
        var resize = Message(kind: .resize)
        resize.rows = 50
        resize.cols = 200
        var signal = Message(kind: .signal)
        signal.signal = "INT"
        var ack = Message(kind: .ack)
        ack.seq = 7
        var close = Message(kind: .close)
        close.reason = "bye"
        for m in [hello, data, resize, signal, ack, close] {
            XCTAssertEqual(try Message.decode(m.encode()), m)
            XCTAssertEqual(try Message.decodeJSON(m.encodeJSON()), m)
        }
    }

    func testDecodeErrors() {
        XCTAssertThrowsError(try Message.decode(Data([1])))
        XCTAssertThrowsError(try Message.decode(Data([2, 0x80]))) // truncated varint
        XCTAssertThrowsError(try Message.decode(Data([5, 1, 9]))) // ack with a body
        XCTAssertThrowsError(try Message.decode(Data([3, 0, 1]))) // resize missing cols
        XCTAssertThrowsError(try Message.decodeJSON(Data(#"{"v":2,"type":"ack","seq":0}"#.utf8)))
    }
}
