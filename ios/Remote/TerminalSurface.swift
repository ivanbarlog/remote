import RemoteCore
import SwiftTerm
import SwiftUI
import UIKit

/// The only place that knows about SwiftTerm (ADR-005). Bytes from the agent go to `feed`, keystrokes and size
/// changes go to the controller.
@MainActor
final class TerminalSurface: NSObject, TerminalViewDelegate {
    let view: TerminalView
    private let controller: SessionController

    init(controller: SessionController) {
        self.controller = controller
        view = TerminalView(frame: .zero)
        super.init()
        view.terminalDelegate = self
        view.font = UIFont.monospacedSystemFont(ofSize: 13, weight: .regular)
        controller.attach(self)
    }

    /// Shows or hides the terminal's own keyboard (keys mode).
    func setKeyboard(_ visible: Bool) {
        if visible { _ = view.becomeFirstResponder() } else { _ = view.resignFirstResponder() }
    }

    func feed(_ bytes: Data) {
        view.feed(byteArray: ArraySlice(bytes))
    }

    nonisolated func send(source: TerminalView, data: ArraySlice<UInt8>) {
        let bytes = Data(data)
        MainActor.assumeIsolated { controller.send(bytes) }
    }

    nonisolated func sizeChanged(source: TerminalView, newCols: Int, newRows: Int) {
        MainActor.assumeIsolated { controller.resize(rows: newRows, cols: newCols) }
    }

    nonisolated func setTerminalTitle(source: TerminalView, title: String) {}
    nonisolated func hostCurrentDirectoryUpdate(source: TerminalView, directory: String?) {}
    nonisolated func scrolled(source: TerminalView, position: Double) {}
    nonisolated func requestOpenLink(source: TerminalView, link: String, params: [String: String]) {}
    nonisolated func bell(source: TerminalView) {}
    nonisolated func clipboardCopy(source: TerminalView, content: Data) {
        let text = String(decoding: content, as: UTF8.self)
        MainActor.assumeIsolated { UIPasteboard.general.string = text }
    }
    nonisolated func rangeChanged(source: TerminalView, startY: Int, endY: Int) {}
    nonisolated func iTermContent(source: TerminalView, content: ArraySlice<UInt8>) {}
}

struct TerminalRepresentable: UIViewRepresentable {
    let surface: TerminalSurface
    /// Keys mode: the terminal takes the keyboard and sends every key. Line mode leaves it to the composer.
    let keysMode: Bool

    func makeUIView(context: Context) -> TerminalView {
        let view = surface.view
        let keys = keysMode
        DispatchQueue.main.async { if keys { _ = view.becomeFirstResponder() } }
        return view
    }

    func updateUIView(_ uiView: TerminalView, context: Context) {}
}
