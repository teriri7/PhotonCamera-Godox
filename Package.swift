// swift-tools-version: 5.9
import PackageDescription

let package = Package(
    name: "GodoxTimingCore",
    targets: [
        .target(name: "GodoxTimingCore", path: "Core"),
        .testTarget(name: "GodoxTimingCoreTests", dependencies: ["GodoxTimingCore"], path: "Tests"),
    ]
)
