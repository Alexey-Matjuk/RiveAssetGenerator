// swift-tools-version: 6.2
import PackageDescription

let package = Package(name: "RiveAssetGenerator", platforms: [.macOS(.v14)], products: [
    .plugin(name: "RiveCatalogPlugin", targets: ["RiveCatalogPlugin"]),
], targets: [
    .binaryTarget(name: "RiveCatalogBinary", url: "https://github.com/Alexey-Matjuk/RiveAssetGenerator/releases/download/0.1.0/rive-catalog-swiftpm-0.1.0.artifactbundleindex", checksum: "39c708ab3fe631cba2b2ffc77e943530f35ceea5bf956e399eeac01d14557cf5"),
    .plugin(name: "RiveCatalogPlugin", capability: .buildTool(), dependencies: ["RiveCatalogBinary"]),
])
