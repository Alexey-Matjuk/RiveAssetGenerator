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

    static func bundleSource(mode: SwiftBundleMode) -> String {
        switch mode {
        case .module: "private var __riveResourceBundle: Bundle { Bundle.module }"
        case .target: """
            private final class __RiveCatalogBundleMarker: NSObject {}
            private var __riveResourceBundle: Bundle { Bundle(for: __RiveCatalogBundleMarker.self) }
            """
        }
    }
}
