// AgentKit and remote-agent are macOS only. CI builds the whole package for iOS, which has no Process or launchd.
#if os(macOS)
import XCTest
@testable import AgentKit

final class TerminalRepliesTests: XCTestCase {
    private func strip(_ text: String) -> String {
        String(decoding: TerminalReplies.strip(Data(text.utf8)), as: UTF8.self)
    }

    func testRemovesTheRepliesSeenOnThePhone() {
        // What SwiftTerm sent in answer to tmux's attach queries (DA1, DA2, DECRPM, window size), between typed text.
        let replies = "\u{1B}[?65;4;1;2;6;21;22;17;28c\u{1B}[>65;20;1c\u{1B}[?2026;2$y\u{1B}[8;49;117t"
            + "\u{1B}P>|SwiftTerm 1.99.6\u{1B}\\\u{1B}]11;rgb:0000/0000/0000\u{07}"
        XCTAssertEqual(strip("ls" + replies + "\r"), "ls\r")
    }

    func testKeepsKeys() {
        let keys = "\u{1B}[A\u{1B}[1;5C\u{1B}OP\u{1B}[3~\u{1B}[200~pasted\u{1B}[201~\u{1B}[1;2R\u{1B}x\u{03}"
        XCTAssertEqual(strip(keys), keys)
    }

    func testIncompleteSequencesPassThrough() {
        XCTAssertEqual(strip("\u{1B}[?65;4"), "\u{1B}[?65;4")
        XCTAssertEqual(strip("\u{1B}"), "\u{1B}")
    }
}
#endif
