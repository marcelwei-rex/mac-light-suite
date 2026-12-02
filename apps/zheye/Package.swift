// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "tab-explorer",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "ExplorerCore", targets: ["ExplorerCore"]),
        .executable(name: "TabExplorer", targets: ["TabExplorerApp"]),
    ],
    targets: [
        .target(
            name: "ExplorerCore",
            path: "Sources/ExplorerCore"
        ),
        .executableTarget(
            name: "TabExplorerApp",
            dependencies: ["ExplorerCore"],
            path: "Sources/TabExplorerApp"
        ),
        .executableTarget(
            name: "TabExplorerTests",
            dependencies: ["ExplorerCore"],
            path: "Tests/TabExplorerTests"
        ),
    ]
)
