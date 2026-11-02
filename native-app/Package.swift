// swift-tools-version: 5.9
import PackageDescription

// M1 — Login PoC. SwiftPM executable only (no Xcode project).
// Product (binary) name: adp-master · module name: ADPMaster.
// M2 — ADPCore: verbatim Swift port of poc-extension/core.js + URLSession API client.
// P2 — ADPMasterWidget: WidgetKit extension executable, wrapped into an .appex by
//      `make-app.sh`. It reads the app's snapshot JSON and never talks to ADP.
let package = Package(
    name: "adp-master",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "adp-master", targets: ["ADPMaster"]),
        .library(name: "ADPCore", targets: ["ADPCore"]),
        .executable(name: "ADPMasterWidgetExtension", targets: ["ADPMasterWidget"])
    ],
    targets: [
        .target(
            name: "ADPCore",
            path: "Sources/ADPCore",
            // `Strings` carries the debug-mode keys behind `#if DEBUG_MODE`.
            swiftSettings: [.define("DEBUG_MODE", .when(configuration: .debug))]
        ),
        .executableTarget(
            name: "ADPMaster",
            dependencies: ["ADPCore"],
            path: "Sources/ADPMaster",
            swiftSettings: [
                // Debug-only "debug mode": fake session, fake punches and a
                // frozen clock, so the UI can be exercised offline. Release
                // builds never see any of it (`#if DEBUG_MODE` everywhere).
                .define("DEBUG_MODE", .when(configuration: .debug))
            ]
        ),
        .executableTarget(
            name: "ADPMasterWidget",
            dependencies: ["ADPCore"],
            path: "Sources/ADPMasterWidget",
            linkerSettings: [
                // Xcode links app extensions with this entry point; without it Swift `main`
                // returns, the process exits 0 and chronod never gets widget descriptors.
                .unsafeFlags(["-Xlinker", "-e", "-Xlinker", "_NSExtensionMain"])
            ]
        ),
        .testTarget(
            name: "ADPCoreTests",
            dependencies: ["ADPCore"],
            path: "Tests/ADPCoreTests"
        )
    ]
)
