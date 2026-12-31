// swift-tools-version: 6.2
import PackageDescription

#if os(macOS) && !arch(arm64)
#error("RiveAssetGenerator requires an Apple Silicon Mac.")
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

let package = Package(
    name: "RiveAssetGenerator",
    platforms: [.iOS(.v14), .macOS("13.1"), .tvOS(.v16), .visionOS(.v1), .macCatalyst(.v14)],
    products: [
        .library(name: "RiveAssetCore", targets: ["RiveAssetCore"]),
        .library(name: "RiveMetadata", targets: ["RiveMetadata"]),
        .executable(name: "rive-catalog", targets: ["rive-catalog"]),
        .plugin(name: "RiveCatalogPlugin", targets: ["RiveCatalogPlugin"]),
    ] + appProducts,
    dependencies: appDependencies,
    targets: [
        .target(name: "RiveAssetCore"),
        // Host-side official Rive core only, no feature or rendering dependencies.
        .target(
            name: "RiveRuntimeC",
            path: "Sources/RiveRuntimeC",
            exclude: [
                // The upstream Git submodule is unmodified. Compile only its
                // platform-neutral runtime core.
                "Runtime/.github", "Runtime/.vscode", "Runtime/build", "Runtime/decoders",
                "Runtime/dependencies", "Runtime/dev", "Runtime/renderer", "Runtime/rivinfo",
                "Runtime/scripting", "Runtime/tests", "Runtime/utils", "Runtime/dummy.cpp",
                "Runtime/Doxyfile", "Runtime/LICENSE", "Runtime/README.md", "Runtime/premake5.lua",
                "Runtime/runtime.natvis", "Runtime/src/wasm/web", "Runtime/src/wasm/idl",
                "Runtime/src/lua/lua_scripted_context_apple.mm", "Runtime/src/lua/renderer/lua_gpu_apple.mm",
                "Runtime/src/scriptnet/net_provider_apple.mm", "Runtime/src/scriptnet/socket_apple.mm",
                "Runtime/src/text/font_hb_apple.mm",
                "Runtime/src/text/line_break_dict_thai.cpp", "Runtime/src/text/line_break_dict_lao.cpp",
                "Runtime/src/text/line_break_dict_khmer.cpp", "Runtime/src/text/line_break_dict_burmese.cpp",
            ],
            sources: ["Runtime/src", "MetadataBridge.cpp"],
            publicHeadersPath: "include",
            cxxSettings: [
                .headerSearchPath("Runtime/include"),
                .define("_RIVE_INTERNAL_"),
                .define("RIVE_MACOSX", .when(platforms: [.macOS])),
                .define("RIVE_LINUX", .when(platforms: [.linux])),
                .define("RELEASE", .when(configuration: .release)),
                .define("NDEBUG", .when(configuration: .release)),
                .define("DEBUG", .when(configuration: .debug)),
            ]
        ),
        .target(name: "RiveMetadata", dependencies: ["RiveRuntimeC"]),
        .executableTarget(name: "rive-catalog", dependencies: ["RiveMetadata"], path: "Sources/RiveCatalogCLI"),
        .plugin(name: "RiveCatalogPlugin", capability: .buildTool(), dependencies: ["rive-catalog"]),
        .testTarget(name: "RiveMetadataTests", dependencies: ["RiveMetadata"]),
        .testTarget(name: "RiveCatalogCLITests", dependencies: ["rive-catalog", "RiveMetadata"]),
    ] + appTargets,
    cxxLanguageStandard: .cxx17
)
