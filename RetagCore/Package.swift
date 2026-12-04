// swift-tools-version:5.10
import PackageDescription

// Matching and catalog logic, kept as a package so it builds and tests without the app (`swift test`).
let package = Package(
    name: "RetagCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "RetagCore", targets: ["RetagCore"])],
    targets: [
        .target(name: "RetagCore"),
        .testTarget(name: "RetagCoreTests", dependencies: ["RetagCore"]),
    ]
)
