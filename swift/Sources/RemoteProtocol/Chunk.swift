import Foundation

/// Chunk envelope `{"$rt":1,id,seq,total,len,data}`, mirrors Go `pkg/chunk`.
/// `data` is the base64 of one slice of the body.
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
    public static let maxBodyBytes = 32 * 1024 * 1024
    public static let maxChunkCount = 4096

    public enum Failure: Error, Equatable {
        case malformed, inconsistent
    }

    public static func isChunk(_ payload: Data) -> Bool {
        payload.starts(with: Array("{\"$rt\":".utf8))
    }

    public static func parse(_ payload: Data) throws -> (ChunkEnvelope, Data) {
        guard isChunk(payload),
              let e = try? JSONDecoder().decode(ChunkEnvelope.self, from: payload),
              e.rt == 1,
              (8...32).contains(e.id.utf8.count),
              (1...maxChunkCount).contains(e.total),
              (0..<e.total).contains(e.seq),
              (0...maxBodyBytes).contains(e.len),
              let data = Data(base64Encoded: e.data),
              data.count <= e.len
        else { throw Failure.malformed }
        return (e, data)
    }

    /// Reassembles chunks of one message. Bounded by the declared total and length.
    public struct Reassembler {
        private var parts: [Int: Data] = [:]
        private var total: Int?
        private var length: Int?

        public init() {}

        /// Returns the full body once every chunk has arrived, otherwise nil.
        public mutating func add(_ payload: Data) throws -> Data? {
            let (e, data) = try Chunk.parse(payload)
            if let total, let length, total != e.total || length != e.len {
                throw Failure.inconsistent
            }
            total = e.total
            length = e.len
            parts[e.seq] = data
            guard parts.count == e.total else { return nil }
            var body = Data()
            for i in 0..<e.total { body.append(parts[i]!) }
            guard body.count == e.len else { throw Failure.inconsistent }
            return body
        }
    }
}
