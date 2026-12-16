import RemoteCore
import SwiftUI

/// Full-screen terminal for one device. The connection pauses in the background and resumes on return.
struct SessionView: View {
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
        .navigationTitle(device.deviceID)
        .navigationBarTitleDisplayMode(.inline)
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
