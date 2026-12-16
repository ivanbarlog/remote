import RemoteCore
import SwiftUI

/// Scans (or accepts a pasted) `remote://pair?...` code, redeems the IoT token and stores the device.
struct PairView: View {
    let store: DeviceStore
    let onPaired: (Device) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var pasted = ""
    @State private var sessionID = "main"
    @State private var working = false
    @State private var message: String?

    var body: some View {
        NavigationStack {
            Form {
                if QRScanner.isAvailable {
                    Section("Scan the code from remote-agent pair") {
                        QRScanner { code in pair(code) }
                            .frame(height: 280)
                            .listRowInsets(EdgeInsets())
                    }
                }
                Section("Or paste the code") {
                    TextField("remote://pair?…", text: $pasted, axis: .vertical)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(.footnote.monospaced())
                    Button("Pair") { pair(pasted) }.disabled(pasted.isEmpty || working)
                }
                Section("Session") {
                    TextField("Session id", text: $sessionID)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    Text("Must match --session of the agent.").font(.footnote).foregroundStyle(.secondary)
                }
                if let message {
                    Section { Text(message).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Pair a Mac")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                if working { ToolbarItem(placement: .primaryAction) { ProgressView() } }
            }
        }
    }

    private func pair(_ text: String) {
        guard !working else { return }
        let session = sessionID.trimmingCharacters(in: .whitespaces)
        guard Topic.isSafeID(session) else {
            message = "The session id may contain only letters, digits, - and _."
            return
        }
        let code: PairingCode
        do { code = try PairingCode(uri: text.trimmingCharacters(in: .whitespacesAndNewlines)) } catch {
            message = "That is not a remote pairing code."
            return
        }
        guard code.pairingURL != nil else {
            message = "This code has no pairing URL. Start remote-agent pair with --pairing-url."
            return
        }
        working = true
        message = nil
        Task {
            defer { working = false }
            do {
                let key = try PhoneIdentity.load()
                let token = try await HTTPPairingClient().redeem(code: code, phoneKey: key.publicKey)
                try store.add(code: code, token: token, sessionID: session)
                guard let device = store.devices.first(where: { $0.deviceID == code.deviceID }) else { return }
                dismiss()
                onPaired(device)
            } catch PairingClientError.rejected(400) {
                message = "The code was already used or has expired. Run remote-agent pair again."
            } catch {
                message = "Pairing failed: \(error.localizedDescription)"
            }
        }
    }
}
