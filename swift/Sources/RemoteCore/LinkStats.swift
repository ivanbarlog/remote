import Foundation

/// Traffic counters for one `SessionLink`, for tuning and cost estimates. Counts what crosses MQTT: one publish is one
/// IoT message, and IoT bills a message per started 5 KB.
public struct LinkStats: Codable, Equatable {
    public static let billingUnit = 5 * 1024

    public var publishesOut = 0
    public var bytesOut = 0
    /// IoT billing units for the publishes above (each publish is ceil(size / 5 KB)).
    public var billedOut = 0
    public var failedPublishes = 0
    public var messagesIn = 0
    public var bytesIn = 0
    public var billedIn = 0
    public var connects = 0
    /// `hello` frames sent because output stayed unacked or a resync went unanswered (lost QoS 0 frames).
    public var probes = 0

    public init() {}

    mutating func countOut(_ size: Int) {
        publishesOut += 1
        bytesOut += size
        billedOut += Self.units(size)
    }

    mutating func countIn(_ size: Int) {
        messagesIn += 1
        bytesIn += size
        billedIn += Self.units(size)
    }

    static func units(_ size: Int) -> Int { max(1, (size + billingUnit - 1) / billingUnit) }

    /// Field-wise sum, for merging intervals into a daily total.
    public static func + (left: LinkStats, right: LinkStats) -> LinkStats {
        var sum = left
        sum.publishesOut += right.publishesOut
        sum.bytesOut += right.bytesOut
        sum.billedOut += right.billedOut
        sum.failedPublishes += right.failedPublishes
        sum.messagesIn += right.messagesIn
        sum.bytesIn += right.bytesIn
        sum.billedIn += right.billedIn
        sum.connects += right.connects
        sum.probes += right.probes
        return sum
    }

    /// Field-wise difference, for "what happened since the last write".
    public static func - (left: LinkStats, right: LinkStats) -> LinkStats {
        var difference = left
        difference.publishesOut -= right.publishesOut
        difference.bytesOut -= right.bytesOut
        difference.billedOut -= right.billedOut
        difference.failedPublishes -= right.failedPublishes
        difference.messagesIn -= right.messagesIn
        difference.bytesIn -= right.bytesIn
        difference.billedIn -= right.billedIn
        difference.connects -= right.connects
        difference.probes -= right.probes
        return difference
    }
}
