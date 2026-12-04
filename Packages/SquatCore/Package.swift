// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SquatCore",
    platforms: [.iOS(.v18), .macOS(.v15)],  // macOS so `swift test` runs fast without a simulator
    products: [
        .library(name: "SquatCore", targets: ["SquatCore"]),
    ],
    targets: [
        .target(name: "SquatCore"),
        .testTarget(name: "SquatCoreTests", dependencies: ["SquatCore"]),
    ]
)
