// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import Foundation

/// Removes a terminal's answers to queries from the phone's input before it reaches tmux.
///
/// The tmux client queries the outer terminal when it attaches (device attributes, version, modes, size, colours)
/// and waits about a second for the answers. The agent attaches long before a phone connects, so the phone sees
/// those queries later, in replayed output, and SwiftTerm answers them. tmux no longer expects the answers by then
/// and passes them to the shell as typed text (`65;4;1;2;6c` at the prompt). tmux works without them.
///
/// Only sequences that no key produces are removed: CSI `?`/`>` … `c` (DA1, DA2), CSI … `$y` (DECRPM),
/// CSI digits `t` (window reports), and every DCS and OSC string. Cursor position reports (CSI … `R`) stay,
/// because Shift+F3 sends the same bytes.
public enum TerminalReplies {
    public static func strip(_ input: Data) -> Data {
        let bytes = [UInt8](input)
        guard bytes.contains(escape) else { return input }
        var output = [UInt8]()
        output.reserveCapacity(bytes.count)
        var index = 0
        while index < bytes.count {
            if bytes[index] == escape, let end = replyEnd(bytes, from: index) {
                index = end
                continue
            }
            output.append(bytes[index])
            index += 1
        }
        return Data(output)
    }

    private static let escape: UInt8 = 0x1B
    private static let bell: UInt8 = 0x07

    /// The index after the reply that starts at `start`, or nil when it is not a complete reply.
    private static func replyEnd(_ bytes: [UInt8], from start: Int) -> Int? {
        guard start + 1 < bytes.count else { return nil }
        let kind = bytes[start + 1]
        if kind == UInt8(ascii: "[") { return csiReplyEnd(bytes, from: start + 2) }
        if kind == UInt8(ascii: "P") || kind == UInt8(ascii: "]") { return stringEnd(bytes, from: start + 2, bellEnds: kind == UInt8(ascii: "]")) }
        return nil
    }

    private static func csiReplyEnd(_ bytes: [UInt8], from start: Int) -> Int? {
        var index = start
        let prefix = index < bytes.count ? bytes[index] : 0
        let private_ = prefix == UInt8(ascii: "?") || prefix == UInt8(ascii: ">")
        if private_ { index += 1 }
        let digitsStart = index
        while index < bytes.count, isParameter(bytes[index]) { index += 1 }
        guard index < bytes.count else { return nil }
        let final = bytes[index]
        if final == UInt8(ascii: "c"), private_ { return index + 1 }
        if final == UInt8(ascii: "$"), index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "y") { return index + 2 }
        if final == UInt8(ascii: "t"), !private_, index > digitsStart { return index + 1 }
        return nil
    }

    /// DCS and OSC end with ST (ESC \). OSC may also end with BEL.
    private static func stringEnd(_ bytes: [UInt8], from start: Int, bellEnds: Bool) -> Int? {
        var index = start
        while index < bytes.count {
            if bellEnds, bytes[index] == bell { return index + 1 }
            if bytes[index] == escape, index + 1 < bytes.count, bytes[index + 1] == UInt8(ascii: "\\") { return index + 2 }
            index += 1
        }
        return nil
    }

    private static func isParameter(_ byte: UInt8) -> Bool {
        (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(byte) || byte == UInt8(ascii: ";")
    }
}
#endif
