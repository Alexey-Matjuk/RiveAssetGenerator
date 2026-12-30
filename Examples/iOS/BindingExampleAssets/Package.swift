// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "BindingExampleAssets",
    platforms: [.iOS(.v17)],
    products: [
        .library(name: "BindingExampleAssets", targets: ["BindingExampleAssets"])
    ],
    dependencies: [
        .package(name: "RiveAssetGenerator", path: "../../.."),
        .package(url: "https://github.com/rive-app/rive-ios.git", exact: "6.32.1")
    ],
    targets: [
        .target(
            name: "BindingExampleAssets",
            dependencies: [.product(name: "RiveRuntime", package: "rive-ios")],
            resources: [.process("Resources")],
            plugins: [.plugin(name: "RiveCatalogPlugin", package: "RiveAssetGenerator")]
        )
    ]
)
