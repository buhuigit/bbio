// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MeridianCore",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "MeridianCore", type: .static, targets: ["MeridianCore"]),
        .library(name: "MeridianProbeSupport", type: .static, targets: ["MeridianProbeSupport"]),
        .executable(name: "MeridianProbes", targets: ["MeridianProbes"]),
        .executable(name: "MeridianReliability", targets: ["MeridianReliability"]),
        .executable(name: "MeridianBenchmarks", targets: ["MeridianBenchmarks"])
    ],
    dependencies: [
        .package(url: "https://github.com/swiftlang/swift-markdown.git", exact: "0.6.0"),
        .package(url: "https://github.com/swiftlang/swift-cmark.git", exact: "0.6.0"),
        .package(url: "https://github.com/apple/swift-docc-plugin", exact: "1.4.3")
    ],
    targets: [
        .systemLibrary(name: "CSQLite"),
        .target(name: "MeridianCore", dependencies: ["CSQLite", .product(name: "Markdown", package: "swift-markdown")]),
        .target(name: "MeridianProbeSupport", dependencies: ["MeridianCore", "CSQLite"]),
        .executableTarget(name: "MeridianProbes", dependencies: ["MeridianCore", "MeridianProbeSupport"]),
        .executableTarget(name: "MeridianReliability", dependencies: ["MeridianCore"]),
        .executableTarget(name: "MeridianBenchmarks", dependencies: ["MeridianCore"]),
        .testTarget(name: "MeridianCoreTests", dependencies: ["MeridianCore", "MeridianProbeSupport"])
    ],
    swiftLanguageModes: [.v6]
)
