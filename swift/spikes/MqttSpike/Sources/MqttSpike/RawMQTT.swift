import Foundation

/// Minimal MQTT 3.1.1 CONNECT encoder and CONNACK decoder, enough to prove authentication on transports
/// that have no MQTT client library (URLSessionWebSocketTask, Network.framework).
public enum RawMQTT {
    public static func connectPacket(clientID: String, username: String?, password: String?) -> Data {
        var body = Data()
        body.append(lengthPrefixed("MQTT"))
        body.append(4)  // protocol level 3.1.1
        var flags: UInt8 = 0x02  // clean session
        if username != nil { flags |= 0x80 }
        if password != nil { flags |= 0x40 }
        body.append(flags)
        body.append(contentsOf: [0x00, 0x1E])  // keep alive 30s
        body.append(lengthPrefixed(clientID))
        if let username { body.append(lengthPrefixed(username)) }
        if let password { body.append(lengthPrefixed(password)) }
        var packet = Data([0x10])
        packet.append(remainingLength(body.count))
        packet.append(body)
        return packet
    }

    /// Returns the CONNACK return code, or nil when the bytes are not a CONNACK.
    public static func connackReturnCode(_ data: Data) -> UInt8? {
        let b = [UInt8](data)
        guard b.count >= 4, b[0] == 0x20, b[1] == 0x02 else { return nil }
        return b[3]
    }

    static func lengthPrefixed(_ s: String) -> Data {
        let bytes = Data(s.utf8)
        return Data([UInt8(bytes.count >> 8), UInt8(bytes.count & 0xFF)]) + bytes
    }

    static func remainingLength(_ n: Int) -> Data {
        var out = Data()
        var x = n
        repeat {
            var byte = UInt8(x % 128)
            x /= 128
            if x > 0 { byte |= 0x80 }
            out.append(byte)
        } while x > 0
        return out
    }
}
