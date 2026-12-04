// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WhatsAppRelayBar",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "WhatsAppRelayBar",
            path: "Sources/WhatsAppRelayBar"
        )
    ]
)
