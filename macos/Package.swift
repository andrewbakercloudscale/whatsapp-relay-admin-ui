// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "WhatsAppRelayUI",
    platforms: [.macOS(.v14)],
    targets: [
        .executableTarget(
            name: "WhatsAppRelayUI",
            path: "Sources/WhatsAppRelayUI"
        )
    ]
)
