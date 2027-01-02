// swift-tools-version: 6.2
import PackageDescription

#if os(macOS) && arch(arm64)
let binary = Target.binaryTarget(name: "RiveCatalogBinary", url: "https://github.com/Alexey-Matjuk/TypeRive/releases/download/0.2.0/rive-catalog-swiftpm-0.2.0-macos-aarch64.zip", checksum: "231bb747e4c55cd35c4effc8da91e57364333173d682536c9bac3a6c350f9c8b")
#elseif os(Linux) && arch(x86_64)
let binary = Target.binaryTarget(name: "RiveCatalogBinary", url: "https://github.com/Alexey-Matjuk/TypeRive/releases/download/0.2.0/rive-catalog-swiftpm-0.2.0-linux-x86_64.zip", checksum: "e480016806e11b412691f2c9effb4f45ac195ecba1c2ed7a12c77a7cff8e14d5")
#else
#error("TypeRive has no prebuilt tool for this build host.")
#endif

// The app-side SDK is available on Apple build hosts only. The Linux host
// CLI and neutral generated resource product never link the Apple runtime.
#if os(macOS)
let appProducts: [Product] = [.library(name: "RiveAssetRuntime", targets: ["RiveAssetRuntime"])]
let appDependencies: [Package.Dependency] = [.package(url: "https://github.com/rive-app/rive-ios.git", exact: "6.32.1")]
let appTargets: [Target] = [.target(name: "RiveAssetRuntime", dependencies: [
    "RiveAssetCore", .product(name: "RiveRuntime", package: "rive-ios")
])]
#else
let appProducts: [Product] = []
let appDependencies: [Package.Dependency] = []
let appTargets: [Target] = []
#endif

let package = Package(name: "TypeRive", platforms: [.iOS(.v14), .macOS("13.1"), .tvOS(.v16), .visionOS(.v1), .macCatalyst(.v14)], products: [
    .library(name: "RiveAssetCore", targets: ["RiveAssetCore"]),
    .plugin(name: "RiveCatalogPlugin", targets: ["RiveCatalogPlugin"]),
] + appProducts, dependencies: appDependencies, targets: [
    .target(name: "RiveAssetCore"),
    binary,
    .plugin(name: "RiveCatalogPlugin", capability: .buildTool(), dependencies: ["RiveCatalogBinary"]),
] + appTargets)
