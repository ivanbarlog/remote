// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "RemoteCore",
    platforms: [
        .macOS(.v13),
        .iOS(.v16),
    ],
    products: [
        .library(name: "RemoteCore", targets: ["RemoteCore"]),
        .executable(name: "remote-agent", targets: ["remote-agent"]),
        .executable(name: "remote-client", targets: ["remote-client"]),
    ],
    dependencies: [
        .package(url: "https://github.com/swift-server-community/mqtt-nio.git", exact: "2.13.0"),
        // Declared explicitly because Xcode does not resolve transitive modules for iOS builds.
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.106.1"),
        .package(url: "https://github.com/apple/swift-nio-ssl.git", exact: "2.39.0"),
        .package(url: "https://github.com/apple/swift-nio-transport-services.git", exact: "1.28.1"),
        // CryptoKit on Apple platforms. swift-crypto provides the same API on Linux.
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "5.3.0"),
    ],
    targets: [
        // Shared by the agent and the iOS app: protocol, topics, chunking, session state machine, transport interface.
        .target(name: "RemoteCore", dependencies: [
            .product(name: "MQTTNIO", package: "mqtt-nio"),
            .product(name: "NIOCore", package: "swift-nio"),
            .product(name: "NIOTransportServices", package: "swift-nio-transport-services", condition: .when(platforms: [.macOS, .iOS])),
            .product(name: "NIOPosix", package: "swift-nio", condition: .when(platforms: [.linux])),
            .product(name: "NIOSSL", package: "swift-nio-ssl", condition: .when(platforms: [.linux])),
            .product(name: "Crypto", package: "swift-crypto", condition: .when(platforms: [.linux])),
        ]),
        // Thin C shim for forkpty and TIOCSWINSZ, which Swift cannot call directly.
        .target(
            name: "CPty",
            linkerSettings: [.linkedLibrary("util", .when(platforms: [.linux]))]
        ),
        // Mac agent internals: PTY and loopback mode.
        .target(name: "AgentKit", dependencies: ["RemoteCore", "CPty"]),
        .executableTarget(name: "remote-agent", dependencies: ["AgentKit", "RemoteCore"]),
        // CLI test client: attaches the local terminal to an agent session.
        .executableTarget(name: "remote-client", dependencies: ["RemoteCore", "CPty"]),
        .testTarget(name: "RemoteCoreTests", dependencies: ["RemoteCore"]),
        .testTarget(name: "AgentKitTests", dependencies: ["AgentKit", "RemoteCore"]),
    ]
)
