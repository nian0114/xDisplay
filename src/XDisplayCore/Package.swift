// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "XDisplayCore",
    platforms: [.macOS(.v14), .iOS(.v17), .watchOS(.v10)],
    products: [
        // 与平台无关的线上协议：Mac、iOS、watchOS 共用；Android 按 docs/PROTOCOL.md 实现。
        .library(name: "XDisplayProtocol", targets: ["XDisplayProtocol"]),
        .library(name: "XDisplayCore", targets: ["XDisplayCore"]),
    ],
    targets: [
        .target(name: "XDisplayProtocol"),
        .target(name: "XDisplayCore", dependencies: ["XDisplayProtocol"]),
        .testTarget(name: "XDisplayProtocolTests", dependencies: ["XDisplayProtocol"]),
        .testTarget(name: "XDisplayCoreTests", dependencies: ["XDisplayCore"]),
    ],
    swiftLanguageVersions: [.v5]
)
