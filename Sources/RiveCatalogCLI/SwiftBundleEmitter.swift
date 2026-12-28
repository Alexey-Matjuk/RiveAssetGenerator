import Foundation
import RiveMetadata

enum SwiftBundleMode: String {
    case target, module
}

/// The SDK's local source accepts a bundle-relative path. Preserve directory
/// suffixes from build inputs so both flattened and copied resources resolve.
enum SwiftBundleEmitter {
    static func candidates(files: [URL], roots: [URL]) -> [String: [String]] {
        let rootParts = roots.map { $0.resolvingSymlinksInPath().standardizedFileURL.pathComponents }
        var result: [String: [String]] = [:]
        for file in files {
            let path = file.deletingLastPathComponent().resolvingSymlinksInPath()
                .appendingPathComponent(file.lastPathComponent).standardizedFileURL.deletingPathExtension().pathComponents
            var names = Set<String>()
            for root in rootParts where path.count > root.count && Array(path.prefix(root.count)) == root {
                let relative = Array(path.dropFirst(root.count))
                guard relative.count > 1 else { continue }
                // Check candidate suffixes for flattened and copied resources.
                for count in 2...relative.count { names.insert(relative.suffix(count).joined(separator: "/")) }
            }
            if let stem = path.last, !names.isEmpty {
                result[stem] = names.sorted {
                    let lhs = $0.split(separator: "/").count, rhs = $1.split(separator: "/").count
                    return lhs == rhs ? $0 < $1 : lhs < rhs
                }
            }
        }
        return result
    }

    static func emit(_ entries: [RiveCatalogEntry], mode: SwiftBundleMode, candidates: [String: [String]]) -> [String] {
        let nested = entries.filter { !(candidates[$0.resource] ?? []).isEmpty }
        var lines = ["", "#if canImport(RiveRuntime)", "import RiveRuntime", ""]
        if mode == .target {
            lines += ["private final class __RiveCatalogBundleMarker: NSObject {}", ""]
        }
        lines += [
            "private enum RiveCatalogResourceError: LocalizedError {",
            "    case missing(String), ambiguous(String)",
            "    var errorDescription: String? {",
            "        switch self {",
            "        case .missing(let name): \"Rive resource \\(name).riv is not bundled.\"",
            "        case .ambiguous(let name): \"Multiple bundled resources match \\(name).riv.\"",
            "        }",
            "    }",
            "}", "",
            "extension RiveRuntime.Source {",
            "    static func local(_ asset: RiveAsset, bundle customBundle: Bundle? = nil) throws -> Self {",
            mode == .module ? "        let bundle = customBundle ?? Bundle.module" : "        let bundle = customBundle ?? Bundle(for: __RiveCatalogBundleMarker.self)",
            nested.isEmpty ? "        let names = [asset.rawValue]" : "        var names = [asset.rawValue]",
        ]
        if !nested.isEmpty {
            lines.append("        switch asset {")
            for entry in nested {
                let list = candidates[entry.resource, default: []].map(SwiftEmitter.literal).joined(separator: ", ")
                lines.append("        case .`\(entry.identifier)`: names += [\(list)]")
            }
            if nested.count < entries.count { lines.append("        default: break") }
            lines.append("        }")
        }
        lines += [
            "        var matches: [URL: String] = [:]",
            "        for name in names {",
            "            if let url = bundle.url(forResource: name, withExtension: \"riv\") { matches[url.standardizedFileURL] = name }",
            "        }",
            "        guard !matches.isEmpty else { throw RiveCatalogResourceError.missing(asset.rawValue) }",
            "        guard matches.count == 1, let name = matches.values.first else { throw RiveCatalogResourceError.ambiguous(asset.rawValue) }",
            "        return .local(name, bundle)",
            "    }",
            "}", "",
        ]
        return lines + SwiftSelectionEmitter.runtimeOverloads + ["#endif", ""]
    }
}
