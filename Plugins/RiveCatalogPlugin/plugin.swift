import Foundation
import PackagePlugin
#if canImport(UniformTypeIdentifiers)
import UniformTypeIdentifiers
#endif

@main
struct RiveCatalogPlugin: BuildToolPlugin {
    func createBuildCommands(context: PluginContext, target: Target) async throws -> [Command] {
        guard let target = target as? SourceModuleTarget else { return [] }
        let resources = target.sourceFiles.filter { $0.type == .resource }.map(\.url)
        return try commands(resources: resources,
                            directory: context.package.directoryURL,
                            outputDirectory: context.pluginWorkDirectoryURL,
                            executable: context.tool(named: "rive-catalog").url,
                            moduleBundle: !resources.isEmpty)
    }

    private func commands(resources: [URL], directory: URL, outputDirectory: URL, executable: URL,
                          moduleBundle: Bool) throws -> [Command] {
        let config = directory.appendingPathComponent("RiveCatalog.json")
        let hasConfig = FileManager.default.fileExists(atPath: config.path)
        func identity(_ file: URL) -> URL {
            file.deletingLastPathComponent().resolvingSymlinksInPath()
                .appendingPathComponent(file.lastPathComponent).standardizedFileURL
        }

        // The target's build-system-declared resources are the only discovery
        // roots. A copied directory is one resource, so expand its loose files.
        var inputs = Set<URL>(), copiedDirectories = Set<URL>()
        let keys: Set<URLResourceKey> = [.isDirectoryKey, .isRegularFileKey, .isSymbolicLinkKey]
        for resource in resources {
            let values = try resource.resourceValues(forKeys: keys)
            guard values.isSymbolicLink != true else { continue }
            if values.isRegularFile == true, resource.pathExtension == "riv" {
                inputs.insert(identity(resource))
            } else if values.isDirectory == true, try isLooseFolder(resource) {
                let root = resource.resolvingSymlinksInPath().standardizedFileURL
                guard let enumerator = FileManager.default.enumerator(at: root, includingPropertiesForKeys: Array(keys),
                                                                    options: [.skipsHiddenFiles]) else { continue }
                copiedDirectories.insert(root)
                for case let file as URL in enumerator {
                    let values = try file.resourceValues(forKeys: keys)
                    // Foundation does not traverse symlinks. Calling
                    // skipDescendants on a symlink can skip a later real folder.
                    guard values.isSymbolicLink != true else { continue }
                    guard values.isRegularFile == true, file.pathExtension == "riv",
                          file.resolvingSymlinksInPath().standardizedFileURL.path.hasPrefix(root.path + "/") else { continue }
                    inputs.insert(identity(file))
                }
            }
        }
        let files = inputs.sorted { $0.path < $1.path }
        let directories = copiedDirectories.sorted { $0.path < $1.path }
        let output = outputDirectory.appendingPathComponent("RiveAsset.generated.swift")
        var arguments = ["--format", "swift", "--output", output.path,
                         "--swift-bundle", moduleBundle ? "module" : "target",
                         "--swift-resource-root", directory.path]
        // A genuinely declared copied directory can be outside the project.
        // Its parent bounds bundle-relative names without scanning that parent.
        for root in Set(directories.map { $0.deletingLastPathComponent() }).sorted(by: { $0.path < $1.path }) {
            arguments += ["--swift-resource-root", root.path]
        }
        if hasConfig { arguments += ["--config", config.path] }
        arguments += files.map(\.path)
        return [.buildCommand(displayName: "Generate typed Rive assets", executable: executable,
                              arguments: arguments, inputFiles: files + directories + (hasConfig ? [config] : []),
                              outputFiles: [output])]
    }

    private func isLooseFolder(_ url: URL) throws -> Bool {
        // Processed resource containers (e.g. asset catalogs) also appear as
        // resource directories in both plugin APIs; they are not loose files.
        #if canImport(UniformTypeIdentifiers)
        return try url.resourceValues(forKeys: [.contentTypeKey]).contentType == .folder
        #else
        // Without platform content types, only expand ordinary extensionless
        // copied folders rather than assuming a package is copied verbatim.
        return url.pathExtension.isEmpty
        #endif
    }
}

#if canImport(XcodeProjectPlugin)
import XcodeProjectPlugin

extension RiveCatalogPlugin: XcodeBuildToolPlugin {
    func createBuildCommands(context: XcodePluginContext, target: XcodeTarget) throws -> [Command] {
        try commands(resources: target.inputFiles.filter { $0.type == .resource }.map(\.url),
                     directory: context.xcodeProject.directoryURL,
                     outputDirectory: context.pluginWorkDirectoryURL,
                     executable: context.tool(named: "rive-catalog").url,
                     moduleBundle: false)
    }
}
#endif
