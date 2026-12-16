import SwiftUI

@main
struct RemoteApp: App {
    @State private var devices = DeviceStore.live()

    var body: some Scene {
        WindowGroup {
            DeviceListView(store: devices)
        }
    }
}
