// swift-tools-version: 6.2
import PackageDescription

let settings: [SwiftSetting] = [
    .swiftLanguageMode(.v6),
    .enableUpcomingFeature("NonisolatedNonsendingByDefault"),
    .enableUpcomingFeature("InferIsolatedConformances"),
]

let package = Package(
    name: "PulseStore",
    platforms: [.iOS(.v18), .macOS(.v15)],
    products: [.library(name: "PulseStore", targets: ["PulseStore"])],
    dependencies: [.package(path: "../PulseCore"), .package(url: "https://github.com/groue/GRDB.swift.git", exact: "7.12.1")],
    targets: [
        .target(name: "PulseStore", dependencies: ["PulseCore", .product(name: "GRDB", package: "GRDB.swift")], swiftSettings: settings),
        .testTarget(name: "PulseStoreTests", dependencies: ["PulseStore", "PulseCore", .product(name: "GRDB", package: "GRDB.swift")], swiftSettings: settings),
    ]
)
