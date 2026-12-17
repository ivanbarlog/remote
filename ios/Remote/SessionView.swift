import RemoteCore
import SwiftUI

/// One Mac: its current session's terminal, and a menu to switch or add sessions. Switching recreates the terminal.
struct SessionView: View {
    let store: DeviceStore
    let device: Device

    @State private var adding = false
    @State private var newSession = ""

    /// The navigation value is a snapshot. The store has the current session.
    private var current: Device { store.devices.first { $0.deviceID == device.deviceID } ?? device }

    var body: some View {
        TerminalSessionView(store: store, device: current)
            .id(current.sessionID)
            .navigationTitle("\(current.deviceID) · \(current.sessionID)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Menu("Sessions", systemImage: "rectangle.stack") {
                        Picker("Session", selection: Binding(
                            get: { current.sessionID }, set: { store.setSession($0, for: current.deviceID) }
                        )) {
                            ForEach(current.sessions, id: \.self) { Text($0).tag($0) }
                        }
                        Button("Add session…", systemImage: "plus") { adding = true }
                        if current.sessions.count > 1 {
                            Button("Forget \(current.sessionID)", systemImage: "minus.circle", role: .destructive) {
                                store.removeSession(current.sessionID, for: current.deviceID)
                            }
                        }
                    }
                }
            }
            .alert("Add session", isPresented: $adding) {
                TextField("Session id", text: $newSession)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Open") {
                    store.setSession(newSession.trimmingCharacters(in: .whitespaces), for: current.deviceID)
                    newSession = ""
                }
                Button("Cancel", role: .cancel) { newSession = "" }
            } message: {
                Text("The session id shown in the Mac app, or --session of remote-agent. Scanning a folder's code adds it too.")
            }
    }
}

/// Full-screen terminal for one session. The connection pauses in the background and resumes on return.
private struct TerminalSessionView: View {
    let store: DeviceStore
    let device: Device

    @Environment(\.scenePhase) private var scenePhase
    @State private var controller: SessionController?
    @State private var surface: TerminalSurface?
    @State private var setupError: String?

    var body: some View {
        VStack(spacing: 0) {
            if let surface, let controller {
                StatusBar(status: controller.status, lostOutput: controller.lostOutput)
                TerminalRepresentable(surface: surface)
            } else if let setupError {
                ContentUnavailableView("Cannot start the session", systemImage: "exclamationmark.triangle", description: Text(setupError))
            } else {
                ProgressView()
            }
        }
        .onAppear(perform: start)
        .onDisappear { controller?.suspend() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { controller?.resume() } else if phase == .background { controller?.suspend() }
        }
    }

    private func start() {
        if let controller {
            controller.resume()
            return
        }
        guard let token = store.token(for: device) else {
            setupError = "No IoT token for this Mac. Pair it again."
            return
        }
        do {
            let key = try PhoneIdentity.load()
            let deviceID = device.deviceID
            let created = try SessionController(
                device: device, token: token, key: key, pairingSecret: store.pendingSecret(for: device),
                onPaired: { [store] in Task { @MainActor in store.markPaired(deviceID) } })
            surface = TerminalSurface(controller: created)
            controller = created
            created.resume()
        } catch {
            setupError = "\(error.localizedDescription)"
        }
    }
}

private struct StatusBar: View {
    let status: SessionController.Status
    let lostOutput: Bool

    var body: some View {
        if let text {
            Text(text)
                .font(.caption)
                .frame(maxWidth: .infinity)
                .padding(4)
                .background(color.opacity(0.2))
        }
    }

    private var text: String? {
        if lostOutput, status == .connected { return "Reconnected after a long gap, screen redrawn" }
        switch status {
        case .connected, .idle: return nil
        case .connecting: return "Connecting…"
        case .reconnecting: return "Reconnecting…"
        case .closed(let reason): return "Session ended (\(reason))"
        case .refused: return "This Mac refused the phone. Pair it again."
        case .failed(let reason): return reason
        }
    }

    private var color: Color {
        switch status {
        case .closed, .refused, .failed: return .red
        default: return .orange
        }
    }
}
