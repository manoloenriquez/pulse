// swift-tools-version: 6.2
import PackageDescription

let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "PulseMetrics",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "PulseMetrics", targets: ["PulseMetrics"])],
    dependencies: [.package(path: "../PulseCore")],
    targets: [
        .target(name: "PulseMetrics", dependencies: ["PulseCore"], swiftSettings: settings),
        .testTarget(name: "PulseMetricsTests", dependencies: ["PulseMetrics", "PulseCore"], swiftSettings: settings),
    ]
)
