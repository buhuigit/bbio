// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MeridianCore",
    platforms: [.macOS(.v14)],
    products: [.library(name: "MeridianCore", targets: ["MeridianCore"])],
    targets: [
        .target(name: "MeridianCore"),
        .testTarget(name: "MeridianCoreTests", dependencies: ["MeridianCore"])
    ],
    swiftLanguageModes: [.v6]
)
