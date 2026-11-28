// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "XDisplayCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "XDisplayCore", targets: ["XDisplayCore"]),
    ],
    targets: [
        .target(name: "XDisplayCore"),
        .testTarget(name: "XDisplayCoreTests", dependencies: ["XDisplayCore"]),
    ],
    swiftLanguageVersions: [.v5]
)
