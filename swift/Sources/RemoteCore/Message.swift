import Foundation

/// Protocol message.
///
/// Binary frame: `[type byte][uvarint seq][body]`. The JSON form is a debug codec.
///
/// `handshake` carries a Noise message in `data` (an empty body from the agent asks the phone to handshake again).
/// `sealed` carries `[8 byte big-endian nonce][ChaChaPoly ciphertext and tag]` in `data`, and the plaintext is another frame.
/// `testdata/protocol.json` is the spec both codecs are checked against.
public struct Message: Equatable {
    public enum Kind: UInt8, CaseIterable {
        case hello = 1, data, resize, signal, ack, close, handshake, sealed

        var name: String {
            switch self {
            case .hello: return "hello"
            case .data: return "data"
            case .resize: return "resize"
            case .signal: return "signal"
            case .ack: return "ack"
            case .close: return "close"
            case .handshake: return "handshake"
            case .sealed: return "sealed"
            }
        }
    }

    public enum Failure: Error, Equatable {
        case unknownType, shortFrame, badJSON
    }

    public static let version: UInt8 = 1

    public var kind: Kind
    public var seq: UInt64 = 0
    public var version: UInt8 = 0
    public var lastSeq: UInt64 = 0
    public var caps: [String] = []
    public var data: Data = Data()
    public var rows: UInt16 = 0
    public var cols: UInt16 = 0
    public var signal: String = ""
    public var reason: String = ""

    public init(kind: Kind) { self.kind = kind }

    // MARK: Binary

    public func encode() -> Data {
        var out = Data([kind.rawValue])
        Message.appendUvarint(&out, seq)
        switch kind {
        case .hello:
            out.append(version)
            Message.appendUvarint(&out, lastSeq)
            out.append(contentsOf: caps.joined(separator: ",").utf8)
        case .data, .handshake, .sealed: out.append(data)
        case .resize:
            Message.appendUvarint(&out, UInt64(rows))
            Message.appendUvarint(&out, UInt64(cols))
        case .signal: out.append(contentsOf: signal.utf8)
        case .close: out.append(contentsOf: reason.utf8)
        case .ack: break
        }
        return out
    }

    public static func decode(_ frame: Data) throws -> Message {
        let b = [UInt8](frame)
        guard b.count >= 2 else { throw Failure.shortFrame }
        guard let kind = Kind(rawValue: b[0]) else { throw Failure.unknownType }
        var i = 1
        var m = Message(kind: kind)
        m.seq = try readUvarint(b, &i)
        let body = Array(b[i...])
        switch kind {
        case .hello:
            guard body.count >= 2 else { throw Failure.shortFrame }
            m.version = body[0]
            var j = 1
            m.lastSeq = try readUvarint(body, &j)
            let caps = String(decoding: body[j...], as: UTF8.self)
            m.caps = caps.isEmpty ? [] : caps.components(separatedBy: ",")
        case .data, .handshake, .sealed: m.data = Data(body)
        case .resize:
            var j = 0
            let r = try readUvarint(body, &j)
            let c = try readUvarint(body, &j)
            guard r <= 0xFFFF, c <= 0xFFFF, j == body.count else { throw Failure.shortFrame }
            m.rows = UInt16(r)
            m.cols = UInt16(c)
        case .signal: m.signal = String(decoding: body, as: UTF8.self)
        case .close: m.reason = String(decoding: body, as: UTF8.self)
        case .ack: guard body.isEmpty else { throw Failure.shortFrame }
        }
        return m
    }

    private static func appendUvarint(_ d: inout Data, _ value: UInt64) {
        var v = value
        while v >= 0x80 {
            d.append(UInt8(v & 0x7F) | 0x80)
            v >>= 7
        }
        d.append(UInt8(v))
    }

    private static func readUvarint(_ b: [UInt8], _ i: inout Int) throws -> UInt64 {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while i < b.count, shift < 64 {
            let byte = b[i]
            i += 1
            result |= UInt64(byte & 0x7F) << shift
            if byte < 0x80 { return result }
            shift += 7
        }
        throw Failure.shortFrame
    }

    // MARK: JSON debug codec

    private struct Wire: Codable {
        var v: Int
        var type: String
        var seq: UInt64
        var version: UInt8?
        var lastSeq: UInt64?
        var caps: [String]?
        var data: Data?
        var rows: UInt16?
        var cols: UInt16?
        var signal: String?
        var reason: String?
    }

    public static func decodeJSON(_ json: Data) throws -> Message {
        let decoder = JSONDecoder()
        decoder.dataDecodingStrategy = .base64
        guard let w = try? decoder.decode(Wire.self, from: json), w.v == 1 else { throw Failure.badJSON }
        guard let kind = Kind.allCases.first(where: { $0.name == w.type }) else { throw Failure.unknownType }
        var m = Message(kind: kind)
        m.seq = w.seq
        m.version = w.version ?? 0
        m.lastSeq = w.lastSeq ?? 0
        m.caps = w.caps ?? []
        m.data = w.data ?? Data()
        m.rows = w.rows ?? 0
        m.cols = w.cols ?? 0
        m.signal = w.signal ?? ""
        m.reason = w.reason ?? ""
        return m
    }

    public func encodeJSON() throws -> Data {
        var w = Wire(v: 1, type: kind.name, seq: seq)
        if version != 0 { w.version = version }
        if lastSeq != 0 { w.lastSeq = lastSeq }
        if !caps.isEmpty { w.caps = caps }
        if !data.isEmpty { w.data = data }
        if rows != 0 { w.rows = rows }
        if cols != 0 { w.cols = cols }
        if !signal.isEmpty { w.signal = signal }
        if !reason.isEmpty { w.reason = reason }
        let encoder = JSONEncoder()
        encoder.dataEncodingStrategy = .base64
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(w)
    }
}
