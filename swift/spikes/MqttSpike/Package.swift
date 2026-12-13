// swift-tools-version:6.0
import PackageDescription

// Throwaway M0.5 spike. Kept out of swift/Package.swift so the main package stays lean.
let package = Package(
    name: "MqttSpike",
    platforms: [.macOS(.v13), .iOS(.v16)],
    dependencies: [
        .package(url: "https://github.com/swift-server-community/mqtt-nio.git", exact: "2.13.0"),
    ],
    targets: [
        .target(name: "MqttSpike", dependencies: [.product(name: "MQTTNIO", package: "mqtt-nio")]),
        .executableTarget(name: "mqtt-spike", dependencies: ["MqttSpike"]),
        .testTarget(name: "MqttSpikeTests", dependencies: ["MqttSpike"]),
    ],
    swiftLanguageModes: [.v6]
)
