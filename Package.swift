// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "HD500XEditor",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "HD500XKit", targets: ["HD500XKit"]),
        .executable(name: "hd500x-probe", targets: ["hd500x-probe"]),
        .executable(name: "hd500x-mcp", targets: ["hd500x-mcp"]),
        .executable(name: "HD500XEditor", targets: ["HD500XEditor"]),
    ],
    targets: [
        // Protocol, preset format and USB transport. No third-party dependencies:
        // USB goes through Apple's IOUSBHost framework, so no Line 6 kernel driver is needed.
        .target(
            name: "HD500XKit",
            linkerSettings: [
                .linkedFramework("IOKit"),
                .linkedFramework("IOUSBHost"),
            ]
        ),
        // MCP server for AI agents: JSON-RPC, the tone tools and a local Unix socket.
        .target(name: "HD500XAgent", dependencies: ["HD500XKit"]),
        // Command-line probe used to validate the protocol against real hardware.
        .executableTarget(name: "hd500x-probe", dependencies: ["HD500XKit"]),
        // Relay an MCP client launches: stdio <-> the running app's socket.
        .executableTarget(name: "hd500x-mcp", dependencies: ["HD500XAgent"]),
        // SwiftUI editor: live signal chain, editing, preset browser, backups, AI agents.
        // Bundle with scripts/make-app.sh.
        .executableTarget(name: "HD500XEditor", dependencies: ["HD500XKit", "HD500XAgent"]),
        .testTarget(name: "HD500XKitTests", dependencies: ["HD500XKit", "HD500XAgent"]),
    ],
    swiftLanguageModes: [.v5]
)
