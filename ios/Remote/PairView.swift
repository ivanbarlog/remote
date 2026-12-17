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
                    Section("Scan the code from your Mac") {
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
                    Text("Used when the code names no session. Codes from the Mac app do.").font(.footnote).foregroundStyle(.secondary)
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
        working = true
        message = nil
        Task {
            defer { working = false }
            do {
                let device = try await store.pair(uri: text, sessionID: sessionID.trimmingCharacters(in: .whitespaces))
                dismiss()
                onPaired(device)
            } catch {
                message = error.localizedDescription
            }
        }
    }
}
