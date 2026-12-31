import Foundation
import RiveMetadata

@main
struct RiveCatalogCLI {
    static func main() {
        do { try run() }
        catch {
            FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    private static func decodeConfiguration(_ url: URL) throws -> RiveCatalogConfiguration {
        do {
            return try JSONDecoder().decode(RiveCatalogConfiguration.self, from: Data(contentsOf: url))
        } catch let error as DecodingError {
            let context: DecodingError.Context
            switch error {
            case .dataCorrupted(let value), .typeMismatch(_, let value),
                 .valueNotFound(_, let value), .keyNotFound(_, let value):
                context = value
            @unknown default:
                throw error
            }
            let path = context.codingPath.map { String(reflecting: $0.stringValue) }.joined(separator: ".")
            let location = path.isEmpty ? "root" : path
            throw RiveMetadataError("Invalid catalog configuration \(String(reflecting: url.path)) at \(location): \(context.debugDescription)")
        }
    }

    private static func run() throws {
        var args = Array(CommandLine.arguments.dropFirst())
        var format = "swift", output: String?, config: String?
        var bundleMode = SwiftBundleMode.target
        var resourceRoots: [URL] = []
        var files: [URL] = []
        while !args.isEmpty {
            let arg = args.removeFirst()
            switch arg {
            case "--format", "--output", "--config", "--swift-bundle", "--swift-resource-root":
                guard !args.isEmpty else { throw RiveMetadataError("Missing value for \(arg)") }
                let value = args.removeFirst()
                switch arg {
                case "--format": format = value
                case "--output": output = value
                case "--config": config = value
                case "--swift-bundle":
                    guard let mode = SwiftBundleMode(rawValue: value) else { throw RiveMetadataError("Expected target or module Swift bundle") }
                    bundleMode = mode
                default: resourceRoots.append(URL(fileURLWithPath: value, isDirectory: true))
                }
            default:
                guard !arg.hasPrefix("--") else { throw RiveMetadataError("Unknown argument \(arg)") }
                files.append(URL(fileURLWithPath: arg))
            }
        }
        guard let output, ["json", "swift"].contains(format) else {
            throw RiveMetadataError("Usage: rive-catalog --format json|swift --output <file> [--config <json>] [--swift-bundle target|module] [--swift-resource-root <directory>] <.riv files>")
        }
        let configURL = config.map { URL(fileURLWithPath: $0).standardizedFileURL }
        let configuration = try configURL.map(decodeConfiguration) ?? .init()
        if let configURL {
            for warning in configuration.configurationWarnings {
                FileHandle.standardError.write(Data("warning: \(warning) (\(String(reflecting: configURL.path)))\n".utf8))
            }
        }
        let root = configURL?.deletingLastPathComponent() ?? URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
        let catalog = try RiveCatalogBuilder().build(files: files, configuration: configuration)
        let bytes: Data
        if format == "json" {
            let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            bytes = try encoder.encode(catalog) + Data([10])
        } else {
            let candidates = SwiftBundleEmitter.candidates(files: files, roots: resourceRoots.isEmpty ? [root] : resourceRoots)
            bytes = Data(SwiftEmitter.emit(catalog, bundleMode: bundleMode, resourceCandidates: candidates).utf8)
        }
        // Keep identical output untouched so clean incremental consumers are not recompiled.
        let destination = URL(fileURLWithPath: output)
        if (try? Data(contentsOf: destination)) != bytes { try bytes.write(to: destination, options: .atomic) }
    }
}
