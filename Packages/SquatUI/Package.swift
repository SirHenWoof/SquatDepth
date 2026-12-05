// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SquatUI",
    platforms: [.iOS(.v18), .macOS(.v15)],  // macOS so `swift test` runs without a simulator
    products: [
        .library(name: "SquatUI", targets: ["SquatUI"]),
    ],
    dependencies: [
        .package(path: "../SquatCore"),
        .package(path: "../SquatPipeline"),
    ],
    targets: [
        .target(
            name: "SquatUI",
            dependencies: [
                .product(name: "SquatCore", package: "SquatCore"),
                .product(name: "SquatPipeline", package: "SquatPipeline"),
            ],
            swiftSettings: [.enableUpcomingFeature("StrictConcurrency")]
        ),
        .testTarget(
            name: "SquatUITests",
            dependencies: ["SquatUI"]
        ),
    ],
    swiftLanguageModes: [.v6]
)
