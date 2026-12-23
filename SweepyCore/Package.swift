// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SweepyCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "SweepyCore", targets: ["SweepyCore"])
    ],
    targets: [
        .target(name: "SweepyCore"),
        .testTarget(name: "SweepyCoreTests", dependencies: ["SweepyCore"])
    ]
)
