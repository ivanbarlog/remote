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
    ],
    targets: [
        // Shared by the agent and the iOS app: protocol, topics, chunking, session state machine, transport interface.
        .target(name: "RemoteCore"),
        // Thin C shim for forkpty and TIOCSWINSZ, which Swift cannot call directly.
        .target(
            name: "CPty",
            linkerSettings: [.linkedLibrary("util", .when(platforms: [.linux]))]
        ),
        // Mac agent internals: PTY and loopback mode.
        .target(name: "AgentKit", dependencies: ["RemoteCore", "CPty"]),
        .executableTarget(name: "remote-agent", dependencies: ["AgentKit", "RemoteCore"]),
        .testTarget(name: "RemoteCoreTests", dependencies: ["RemoteCore"]),
        .testTarget(name: "AgentKitTests", dependencies: ["AgentKit", "RemoteCore"]),
    ]
)
