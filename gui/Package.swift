// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "MacCleanerApp",
    // 階層表示の DisclosureTableRow が macOS 14 以降のため
    platforms: [.macOS(.v14)],
    targets: [
        // 画面に依存しないロジック（単体テストの対象）
        .target(name: "MacCleanerCore", path: "Sources/MacCleanerCore"),
        .executableTarget(name: "MacCleanerApp", dependencies: ["MacCleanerCore"],
                          path: "Sources/MacCleanerApp"),
        .testTarget(name: "MacCleanerCoreTests", dependencies: ["MacCleanerCore"],
                    path: "Tests/MacCleanerCoreTests"),
    ]
)
