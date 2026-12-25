// swift-tools-version: 6.2
import PackageDescription

let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "PulseServices",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "PulseServices", targets: ["PulseServices"])],
    dependencies: [.package(path: "../PulseCore"), .package(path: "../PulseMetrics"), .package(path: "../PulseStore"), .package(path: "../PulseDevices")],
    targets: [
        .target(name: "PulseServices", dependencies: ["PulseCore", "PulseMetrics", "PulseStore", "PulseDevices"], swiftSettings: settings),
        .testTarget(name: "PulseServicesTests", dependencies: ["PulseServices", "PulseCore", "PulseMetrics", "PulseStore", "PulseDevices"], swiftSettings: settings),
    ]
)
