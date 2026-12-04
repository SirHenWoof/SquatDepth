// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SquatPipeline",
    platforms: [.iOS(.v18), .macOS(.v15)],  // macOS so `swift test` runs without a simulator
    products: [
        .library(name: "SquatPipeline", targets: ["SquatPipeline"]),
        .executable(name: "squat-cli", targets: ["squat-cli"]),
    ],
    dependencies: [
        .package(path: "../SquatCore"),
    ],
    targets: [
        .target(
            name: "SquatPipeline",
            dependencies: [.product(name: "SquatCore", package: "SquatCore")]
        ),
        .executableTarget(
            name: "squat-cli",
            dependencies: ["SquatPipeline", .product(name: "SquatCore", package: "SquatCore")]
        ),
        .testTarget(
            name: "SquatPipelineTests",
            dependencies: ["SquatPipeline", .product(name: "SquatCore", package: "SquatCore")]
        ),
    ]
)
