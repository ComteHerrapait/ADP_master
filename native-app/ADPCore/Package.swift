// swift-tools-version: 5.9
import PackageDescription

// Local Swift package for the shared core only (native-app/ADPCore/).
// The app and the widget extension are built by the Xcode project
// (../ADPMaster.xcodeproj), which consumes ADPCore as a local package.
// The package owns the unit tests: `swift test` here, or ⌘U on scheme ADPMaster.
// M2 — ADPCore: verbatim Swift port of poc-extension/core.js + URLSession API client.
let package = Package(
    name: "adp-master",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "ADPCore", targets: ["ADPCore"])
    ],
    targets: [
        .target(
            name: "ADPCore",
            path: "Sources/ADPCore"
        ),
        .testTarget(
            name: "ADPCoreTests",
            dependencies: ["ADPCore"],
            path: "Tests/ADPCoreTests"
        )
    ]
)
