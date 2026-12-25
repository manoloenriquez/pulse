// swift-tools-version: 6.2
import PackageDescription

let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "PulseDevices",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "PulseDevices", targets: ["PulseDevices"])],
    dependencies: [.package(path: "../PulseCore")],
    targets: [
        .target(name: "PulseDevices", dependencies: ["PulseCore"], swiftSettings: settings),
        .testTarget(name: "PulseDevicesTests", dependencies: ["PulseDevices", "PulseCore"], swiftSettings: settings),
    ]
)
