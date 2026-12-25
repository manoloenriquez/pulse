// swift-tools-version: 6.2
import PackageDescription

let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "PulseCore",
    platforms: [.iOS(.v18), .macOS(.v15), .watchOS(.v11)],
    products: [.library(name: "PulseCore", targets: ["PulseCore"])],
    dependencies: [],
    targets: [
        .target(name: "PulseCore", dependencies: [], swiftSettings: settings),
        .testTarget(name: "PulseCoreTests", dependencies: ["PulseCore"], swiftSettings: settings),
    ]
)
