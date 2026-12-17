import SwiftUI

struct DeviceListView: View {
    let store: DeviceStore

    @State private var pairing = false
    @State private var path: [Device] = []

    var body: some View {
        NavigationStack(path: $path) {
            List {
                ForEach(store.devices) { device in
                    NavigationLink(value: device) {
                        VStack(alignment: .leading) {
                            Text(device.deviceID).font(.headline)
                            Text(device.paired ? device.sessions.joined(separator: ", ") : "pairing not finished")
                                .font(.caption)
                                .foregroundStyle(device.paired ? Color.secondary : Color.orange)
                        }
                    }
                }
                .onDelete { offsets in
                    for index in offsets { store.remove(store.devices[index].deviceID) }
                }
            }
            .overlay {
                if store.devices.isEmpty {
                    ContentUnavailableView(
                        "No Macs yet", systemImage: "laptopcomputer",
                        description: Text("Scan the code in the Remote menu on your Mac, or from `remote-agent pair`."))
                }
            }
            .navigationTitle("Remote")
            .navigationDestination(for: Device.self) { device in SessionView(store: store, device: device) }
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button("Pair", systemImage: "qrcode.viewfinder") { pairing = true }
                }
            }
            .sheet(isPresented: $pairing) {
                PairView(store: store) { device in path = [device] }
            }
            .task { await debugAutoPair() }
            .alert("Error", isPresented: .constant(store.lastError != nil), presenting: store.lastError) { _ in
                Button("OK") { store.lastError = nil }
            } message: { Text($0) }
        }
    }
}

extension DeviceListView {
    /// Simulator debug builds only: pairs with `REMOTE_PAIR_URI` from the launch environment and opens the session,
    /// so the app can be driven without tapping (`SIMCTL_CHILD_REMOTE_PAIR_URI=... xcrun simctl launch ...`).
    /// `REMOTE_OPEN_DEVICE` opens an already paired device instead. Neither exists on a device or in a release build.
    @MainActor
    func debugAutoPair() async {
        #if DEBUG && targetEnvironment(simulator)
        let environment = ProcessInfo.processInfo.environment
        if let uri = environment["REMOTE_PAIR_URI"], !uri.isEmpty {
            do { path = [try await store.pair(uri: uri, sessionID: environment["REMOTE_SESSION"] ?? "main")] } catch {
                store.lastError = "Auto pairing failed: \(error.localizedDescription)"
            }
        } else if let id = environment["REMOTE_OPEN_DEVICE"], let device = store.devices.first(where: { $0.deviceID == id }) {
            if let session = environment["REMOTE_SESSION"] { store.setSession(session, for: id) }
            path = [store.devices.first(where: { $0.deviceID == device.deviceID }) ?? device]
        }
        #endif
    }
}

extension Device: Hashable {
    func hash(into hasher: inout Hasher) { hasher.combine(deviceID) }
}
