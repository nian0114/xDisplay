// swift-tools-version: 5.9
import PackageDescription

// 开发用的命令行「假手机」：复用 XDisplayProtocol，对着真实运行的 Mac 应用验证配对与通信。
let package = Package(
    name: "XDisplayTestClient",
    platforms: [.macOS(.v14)],
    dependencies: [.package(path: "../../XDisplayCore")],
    targets: [
        .executableTarget(
            name: "xdisplay-testclient",
            dependencies: [.product(name: "XDisplayProtocol", package: "XDisplayCore")]
        ),
    ],
    swiftLanguageVersions: [.v5]
)
