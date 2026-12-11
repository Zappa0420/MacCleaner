// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacCleanerApp",
    platforms: [.macOS(.v13)],
    targets: [
        .executableTarget(name: "MacCleanerApp", path: "Sources/MacCleanerApp")
    ]
)
