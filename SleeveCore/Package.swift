// swift-tools-version:5.10
import PackageDescription

// Matching and catalog logic, kept as a package so it builds and tests without the app (`swift test`).
let package = Package(
    name: "SleeveCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "SleeveCore", targets: ["SleeveCore"])],
    targets: [
        .target(name: "SleeveCore"),
        .testTarget(name: "SleeveCoreTests", dependencies: ["SleeveCore"]),
    ]
)
