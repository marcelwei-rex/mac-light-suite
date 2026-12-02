// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "findfast",
    platforms: [.macOS(.v14)],
    products: [
        .executable(name: "findfast", targets: ["FindFastApp"]),
        .executable(name: "ff", targets: ["ff"]),
    ],
    targets: [
        .target(name: "ScannerKit"),
        .target(
            name: "IndexKit",
            dependencies: ["ScannerKit"],
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(name: "QueryKit", dependencies: ["IndexKit"]),
        .target(name: "FindFastCore", dependencies: ["ScannerKit", "IndexKit", "QueryKit"]),
        .executableTarget(name: "FindFastApp", dependencies: ["FindFastCore"]),
        .executableTarget(name: "ff", dependencies: ["FindFastCore"]),
        .executableTarget(
            name: "FindFastTests",
            dependencies: ["ScannerKit", "IndexKit", "QueryKit", "FindFastCore"],
            path: "Tests"
        ),
    ]
)
