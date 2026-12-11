import Foundation

/// Chunk envelope `{"$rt":1,id,seq,total,len,data}`, ported from BeeSolve realtime-core.
/// `len` is the byte length of the complete body. `data` is the standard base64 of one slice of the body.
public struct ChunkEnvelope: Codable, Equatable {
    public var rt: Int
    public var id: String
    public var seq: Int
    public var total: Int
    public var len: Int
    public var data: String

    enum CodingKeys: String, CodingKey {
        case rt = "$rt", id, seq, total, len, data
    }
}

public enum Chunk {
    public static let defaultMaxChunkBytes = 100 * 1024
    public static let maxBodyBytes = 32 * 1024 * 1024
    public static let maxChunkCount = 4096
    public static let maxAssemblies = 64
    public static let assemblyTimeout: TimeInterval = 30
    static let settledCacheSize = 256

    public enum Failure: Error, Equatable {
        case malformed, tooSmall, tooManyChunks, tooManyActive, budgetExceeded, inconsistent
    }

    public static func isChunk(_ payload: Data) -> Bool {
        payload.starts(with: Array("{\"$rt\":".utf8))
    }

    /// `[A-Za-z0-9_-]{8,32}`
    static func isValidID(_ id: String) -> Bool {
        let n = id.utf8.count
        return (8...32).contains(n) && id.utf8.allSatisfy {
            ($0 >= 0x30 && $0 <= 0x39) || ($0 >= 0x41 && $0 <= 0x5A) || ($0 >= 0x61 && $0 <= 0x7A) || $0 == 0x5F || $0 == 0x2D
        }
    }

    public static func newID() -> String {
        (0..<16).map { _ in String(format: "%02x", UInt8.random(in: .min ... .max)) }.joined()
    }

    private static func envelopeJSON(_ e: ChunkEnvelope) throws -> Data {
        let encoder = JSONEncoder()
        // Field order matches the other implementations: $rt, id, seq, total, len, data.
        var out = Data("{\"$rt\":\(e.rt),\"id\":".utf8)
        out.append(try encoder.encode(e.id))
        out.append(Data(",\"seq\":\(e.seq),\"total\":\(e.total),\"len\":\(e.len),\"data\":".utf8))
        out.append(try encoder.encode(e.data))
        out.append(UInt8(ascii: "}"))
        return out
    }

    /// Returns serialized envelopes, each at most `maxChunkBytes` bytes. An empty `id` gets a random one.
    public static func split(_ body: Data, maxChunkBytes: Int = defaultMaxChunkBytes, id: String? = nil) throws -> [Data] {
        let id = id ?? newID()
        guard isValidID(id), body.count <= maxBodyBytes else { throw Failure.malformed }
        let overhead = try envelopeJSON(ChunkEnvelope(rt: 1, id: id, seq: 9_999_999_999, total: 9_999_999_999, len: body.count, data: "")).count
        let raw = (maxChunkBytes - overhead) / 4 * 3
        guard raw >= 1 else { throw Failure.tooSmall }
        let total = max(1, (body.count + raw - 1) / raw)
        guard total <= maxChunkCount else { throw Failure.tooManyChunks }
        let bytes = [UInt8](body)
        return try (0..<total).map { i in
            let lo = i * raw
            let hi = min(lo + raw, bytes.count)
            let slice = Data(bytes[lo..<hi]).base64EncodedString()
            return try envelopeJSON(ChunkEnvelope(rt: 1, id: id, seq: i, total: total, len: bytes.count, data: slice))
        }
    }

    public static func parse(_ payload: Data) throws -> (ChunkEnvelope, Data) {
        guard isChunk(payload),
              let e = try? JSONDecoder().decode(ChunkEnvelope.self, from: payload),
              e.rt == 1,
              isValidID(e.id),
              (1...maxChunkCount).contains(e.total),
              (0..<e.total).contains(e.seq),
              (0...maxBodyBytes).contains(e.len),
              let data = Data(base64Encoded: e.data),
              data.count <= e.len
        else { throw Failure.malformed }
        return (e, data)
    }

    /// Collects chunks with bounded memory: at most 64 concurrent ids, 32 MiB in flight,
    /// and 30 s per assembly. Not thread safe.
    public struct Reassembler {
        private struct Assembly {
            var total: Int
            var length: Int
            var parts: [Int: Data] = [:]
            var bytes = 0
            var started: Date
        }

        private let now: () -> Date
        private var active: [String: Assembly] = [:]
        private var settled: Set<String> = []
        private var order: [String] = []
        private var bytes = 0

        public init(now: @escaping () -> Date = Date.init) { self.now = now }

        public var pending: Int { active.count }

        /// Returns the full body once the last chunk arrives, otherwise nil. Chunks of a completed id are ignored.
        public mutating func add(_ payload: Data) throws -> Data? {
            expire()
            let (e, data) = try Chunk.parse(payload)
            if settled.contains(e.id) { return nil }
            if var a = active[e.id] {
                guard a.total == e.total, a.length == e.len else {
                    drop(e.id)
                    throw Failure.inconsistent
                }
                if a.parts[e.seq] != nil { return nil }
                return try store(&a, e, data)
            }
            guard active.count < Chunk.maxAssemblies else { throw Failure.tooManyActive }
            var a = Assembly(total: e.total, length: e.len, started: now())
            return try store(&a, e, data)
        }

        private mutating func store(_ a: inout Assembly, _ e: ChunkEnvelope, _ data: Data) throws -> Data? {
            if bytes + data.count > Chunk.maxBodyBytes || a.bytes + data.count > a.length {
                drop(e.id)
                throw Failure.budgetExceeded
            }
            a.parts[e.seq] = data
            a.bytes += data.count
            bytes += data.count
            active[e.id] = a
            guard a.parts.count == a.total else { return nil }
            var body = Data()
            for i in 0..<a.total { body.append(a.parts[i]!) }
            drop(e.id)
            settle(e.id)
            guard body.count == a.length else { throw Failure.inconsistent }
            return body
        }

        private mutating func expire() {
            let t = now()
            for (id, a) in active where t.timeIntervalSince(a.started) >= Chunk.assemblyTimeout {
                drop(id)
            }
        }

        private mutating func drop(_ id: String) {
            if let a = active.removeValue(forKey: id) { bytes -= a.bytes }
        }

        private mutating func settle(_ id: String) {
            settled.insert(id)
            order.append(id)
            if order.count > Chunk.settledCacheSize { settled.remove(order.removeFirst()) }
        }
    }
}
