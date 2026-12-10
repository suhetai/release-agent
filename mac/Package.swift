// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "ReleasePanel",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "ReleasePanel", path: "Sources/ReleasePanel")
    ]
)
