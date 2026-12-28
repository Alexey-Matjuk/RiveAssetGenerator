// swift-tools-version: 6.2
import PackageDescription

let package = Package(
    name: "RiveAssetGenerator",
    platforms: [.macOS(.v14)],
    products: [
        .library(name: "RiveMetadata", targets: ["RiveMetadata"]),
        .executable(name: "rive-catalog", targets: ["rive-catalog"]),
        .plugin(name: "RiveCatalogPlugin", targets: ["RiveCatalogPlugin"]),
    ],
    targets: [
        // Host-side official Rive core only, no feature or rendering dependencies.
        .target(
            name: "RiveRuntimeC",
            path: "Sources/RiveRuntimeC",
            exclude: [
                // The upstream Git submodule is unmodified. Compile only its
                // platform-neutral runtime core and our small safety overlay.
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
                "Runtime/src/importers/runtime_object_reader.cpp",
            ],
            sources: ["Runtime/src", "Overlay/src", "MetadataBridge.cpp"],
            publicHeadersPath: "include",
            cxxSettings: [
                // Overlay headers precede their original upstream copies.
                .headerSearchPath("Overlay/include"),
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
    ],
    cxxLanguageStandard: .cxx17
)
