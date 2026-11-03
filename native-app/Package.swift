// swift-tools-version: 5.9
import PackageDescription

// Local Swift package for the shared core only.
// The app and the widget extension are built by the Xcode project
// (ADPMaster.xcodeproj), which consumes ADPCore as a local package.
// This package keeps `swift build` / `swift test` working on ADPCore alone.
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
            path: "Sources/ADPCore",
            // `Strings` carries the debug-mode keys behind `#if DEBUG_MODE`.
            swiftSettings: [.define("DEBUG_MODE", .when(configuration: .debug))]
        ),
        .testTarget(
            name: "ADPCoreTests",
            dependencies: ["ADPCore"],
            path: "Tests/ADPCoreTests"
        )
    ]
)
