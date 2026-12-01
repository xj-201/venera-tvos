// swift-tools-version: 6.0
// The swift-tools-version declares the minimum version of Swift required to build this package.

import PackageDescription

// Note on project structure:
// - `VeneraCore` provides the cross-platform Apple Swift 6 core (Models, JSBridge, Sources,
//   Services, ViewModels) tested via `VeneraCoreTests` on macOS/tvOS.
// - `Sources/VeneraTVApp/` contains the tvOS 17+ SwiftUI Application target sources and
//   `Info.plist`, which link `VeneraCore` inside the Xcode tvOS App target.
// - `Resources/init.js` is the verbatim Venera JS runtime contract bundled into the tvOS App
//   target's Copy Bundle Resources phase (and loaded by path in `VeneraCoreTests`).
let package = Package(
    name: "VeneraTV",
    platforms: [
        .tvOS(.v17),
        .macOS(.v14),
    ],
    products: [
        .library(
            name: "VeneraCore",
            targets: ["VeneraCore"]
        ),
    ],
    targets: [
        .target(
            name: "VeneraCore",
            path: "Sources/VeneraCore",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
        .testTarget(
            name: "VeneraCoreTests",
            dependencies: ["VeneraCore"],
            path: "Tests/VeneraCoreTests",
            swiftSettings: [
                .swiftLanguageMode(.v6),
            ]
        ),
    ]
)
