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
#elseif os(Linux)
// Portable CI only. The Mac uses CryptoKit and has no external dependencies.
package.targets.append(.systemLibrary(name: "CReplayDigest"))
package.targets[0].dependencies.append("CReplayDigest")
#endif
