// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BindingExampleAssets",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "BindingExampleAssets", targets: ["BindingExampleAssets"])
    ],
    dependencies: [
        .package(name: "TypeRive", path: "../../..")
    ],
    targets: [
        .target(
            name: "BindingExampleAssets",
            dependencies: [.product(name: "RiveAssetRuntime", package: "TypeRive")],
            resources: [.process("Resources")],
            plugins: [.plugin(name: "RiveCatalogPlugin", package: "TypeRive")]
        )
    ]
)

