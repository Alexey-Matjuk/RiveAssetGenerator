// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BindingExampleAssets",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "BindingExampleAssets", targets: ["BindingExampleAssets"])
    ],
    dependencies: [
        .package(name: "RiveAssetGenerator", path: "../../..")
    ],
    targets: [
        .target(
            name: "BindingExampleAssets",
            dependencies: [.product(name: "RiveAssetRuntime", package: "RiveAssetGenerator")],
            resources: [.process("Resources")],
            plugins: [.plugin(name: "RiveCatalogPlugin", package: "RiveAssetGenerator")]
        )
    ]
)

