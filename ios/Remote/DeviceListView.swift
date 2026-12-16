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
                            Text(device.paired ? "session \(device.sessionID)" : "pairing not finished")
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
                        description: Text("Run `remote-agent pair` on your Mac and scan its code."))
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
            .alert("Error", isPresented: .constant(store.lastError != nil), presenting: store.lastError) { _ in
                Button("OK") { store.lastError = nil }
            } message: { Text($0) }
        }
    }
}

extension Device: Hashable {
    func hash(into hasher: inout Hasher) { hasher.combine(deviceID) }
}
