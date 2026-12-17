import AppKit
import CoreImage.CIFilterBuiltins
import SwiftUI

@main
struct RemoteMacApp: App {
    @State private var model = MacModel()

    var body: some Scene {
        MenuBarExtra("Remote", systemImage: "iphone.gen3.radiowaves.left.and.right") {
            MenuView(model: model)
        }
        .menuBarExtraStyle(.window)
    }
}

struct MenuView: View {
    let model: MacModel

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if model.agent == nil {
                Text("remote-agent not found").font(.headline)
                Text("Install it with `make mac-app` (to ~/.local/bin).").font(.callout).foregroundStyle(.secondary)
            } else if model.deviceID == nil {
                LoginForm(model: model)
            } else {
                CodeSection(model: model)
                FolderList(model: model)
            }
            if let error = model.error {
                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.red).font(.callout)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                if let deviceID = model.deviceID {
                    Text("\(deviceID) · \(model.pairedPhones) phone\(model.pairedPhones == 1 ? "" : "s")")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if model.working { ProgressView().controlSize(.small) }
                Button("Quit") { NSApplication.shared.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 340)
        .onDisappear { model.hideCode() }
    }
}

private struct CodeSection: View {
    let model: MacModel

    var body: some View {
        if let offer = model.offer {
            VStack(spacing: 6) {
                Text("Scan with Remote on your iPhone").font(.headline)
                QRCode(text: offer.uri).frame(width: 240, height: 240)
                Text("Session \(offer.sessionID)").font(.callout)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    let seconds = max(0, Int(offer.expiresAt.timeIntervalSince(context.date)) - 5)
                    Text("New code in \(seconds / 60):\(String(format: "%02d", seconds % 60))")
                        .font(.caption).foregroundStyle(.secondary).monospacedDigit()
                }
                Button("Hide code") { model.hideCode() }.controlSize(.small)
            }
            .frame(maxWidth: .infinity)
        } else if model.justPaired {
            Label("iPhone paired", systemImage: "checkmark.circle.fill").foregroundStyle(.green).font(.headline)
                .onTapGesture { model.dismissPaired() }
        }
    }
}

private struct FolderList: View {
    let model: MacModel

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Folders").font(.headline)
            if model.folders.isEmpty {
                Text("Add a folder to start a terminal session in it.").font(.callout).foregroundStyle(.secondary)
            }
            ForEach(model.folders) { folder in
                HStack {
                    VStack(alignment: .leading) {
                        Text(folder.name)
                        Text(folder.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    }
                    Spacer()
                    Button { Task { await model.showCode(for: folder) } } label: { Image(systemName: "qrcode") }
                        .help("Show the pairing code for this folder")
                    Button { Task { await model.remove(folder) } } label: { Image(systemName: "trash") }
                        .help("Stop the session and end everything running in it")
                }
                .buttonStyle(.borderless)
            }
            Button("Add folder…", systemImage: "folder.badge.plus") { pickFolder() }
                .disabled(model.working)
        }
    }

    private func pickFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = false
        panel.prompt = "Start session"
        NSApplication.shared.activate(ignoringOtherApps: true)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await model.add(folder: url) }
    }
}

private struct LoginForm: View {
    let model: MacModel

    @State private var deviceID = Host.current().localizedName.map(MacModel.cleanDeviceID) ?? "mac1"
    @State private var endpoint = ""
    @State private var authorizer = "remote-authorizer"
    @State private var pairingURL = ""
    @State private var token = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Set up this Mac").font(.headline)
            Text("The values come from the CDK stack outputs and `bun run issue-token --role agent`.")
                .font(.caption).foregroundStyle(.secondary)
            TextField("Device id", text: $deviceID)
            TextField("IoT endpoint", text: $endpoint)
            TextField("Authorizer", text: $authorizer)
            TextField("Pairing URL", text: $pairingURL)
            SecureField("Agent token", text: $token)
            Button("Save") {
                Task {
                    await model.login(deviceID: deviceID, endpoint: endpoint, authorizer: authorizer,
                                      pairingURL: pairingURL, token: token)
                }
            }
            .disabled(deviceID.isEmpty || endpoint.isEmpty || authorizer.isEmpty || token.isEmpty || model.working)
        }
        .textFieldStyle(.roundedBorder)
    }
}

/// Draws `text` as a QR code with CoreImage, scaled without smoothing.
private struct QRCode: View {
    let text: String

    var body: some View {
        if let image = Self.image(text) {
            Image(nsImage: image).interpolation(.none).resizable().scaledToFit()
        } else {
            Text("Cannot draw the code")
        }
    }

    static func image(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }
        let representation = NSCIImageRep(ciImage: output)
        let image = NSImage(size: representation.size)
        image.addRepresentation(representation)
        return image
    }
}

extension MacModel {
    /// The Mac's name as a device id ("Ivan's MacBook Pro" becomes "Ivan-s-MacBook-Pro").
    nonisolated static func cleanDeviceID(_ name: String) -> String {
        let allowed = Set("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-_")
        let cleaned = String(name.map { allowed.contains($0) ? $0 : "-" }.prefix(60))
        return cleaned.isEmpty ? "mac1" : cleaned
    }
}
