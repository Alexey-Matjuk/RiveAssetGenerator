// swift-tools-version: 6.2
import PackageDescription

#if os(macOS) && arch(arm64)
let binary = Target.binaryTarget(name: "RiveCatalogBinary", url: "https://github.com/Alexey-Matjuk/RiveAssetGenerator/releases/download/0.1.1/rive-catalog-swiftpm-0.1.1-macos-aarch64.zip", checksum: "df4a87e01d94d859f025f261fdc7afcf79af6c23339cb26fce51fe366949c2cd")
#elseif os(macOS) && arch(x86_64)
let binary = Target.binaryTarget(name: "RiveCatalogBinary", url: "https://github.com/Alexey-Matjuk/RiveAssetGenerator/releases/download/0.1.1/rive-catalog-swiftpm-0.1.1-macos-x86_64.zip", checksum: "0f45d94d6293ed955c4e706375baf8c64bb0db6e55c20bac6a4178654b01b10a")
#elseif os(Linux) && arch(x86_64)
let binary = Target.binaryTarget(name: "RiveCatalogBinary", url: "https://github.com/Alexey-Matjuk/RiveAssetGenerator/releases/download/0.1.1/rive-catalog-swiftpm-0.1.1-linux-x86_64.zip", checksum: "26c1ba4f0d96aab460ebb1dfaa8a07bff0bca970f5d42d093773e7cb05c6beaa")
#else
#error("RiveAssetGenerator has no prebuilt tool for this build host.")
#endif

let package = Package(name: "RiveAssetGenerator", platforms: [.macOS(.v14)], products: [
    .plugin(name: "RiveCatalogPlugin", targets: ["RiveCatalogPlugin"]),
], targets: [
    binary,
    .plugin(name: "RiveCatalogPlugin", capability: .buildTool(), dependencies: ["RiveCatalogBinary"]),
])
