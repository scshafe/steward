// swift-tools-version: 5.9
import PackageDescription

// Keep the projection and its tests buildable on the existing Linux runner.
let package = Package(
    name: "Steward",
    platforms: [.macOS(.v14)],
    targets: [
        .target(name: "StewardCore"),
        .testTarget(name: "StewardCoreTests", dependencies: ["StewardCore"])
    ]
)

#if os(macOS)
package.targets.append(.executableTarget(name: "Steward", dependencies: ["StewardCore"]))
#endif
