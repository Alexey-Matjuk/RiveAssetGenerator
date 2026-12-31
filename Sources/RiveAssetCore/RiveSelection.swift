import Foundation

public struct RiveSelection: Sendable {
    public let resourceName: String
    public let metadata: RiveCatalogMetadata
    private let resourceNames: [String]
    private let bundle: Bundle
    private let boardIndex: Int?
    private let machineIndex: Int?

    public struct Identity: Hashable, Sendable {
        public let bundleURL: URL
        public let resourceName: String
        public init(bundleURL: URL, resourceName: String) {
            self.bundleURL = bundleURL; self.resourceName = resourceName
        }
    }

    public var identity: Identity {
        .init(bundleURL: bundle.bundleURL.standardizedFileURL, resourceName: resourceName)
    }

    public init(resourceName: String, metadata: RiveCatalogMetadata, resourceNames: [String],
                bundle: Bundle) {
        self.init(resourceName: resourceName, metadata: metadata, resourceNames: resourceNames,
                  bundle: bundle, boardIndex: nil, machineIndex: nil)
    }

    private init(resourceName: String, metadata: RiveCatalogMetadata, resourceNames: [String],
                 bundle: Bundle, boardIndex: Int?, machineIndex: Int?) {
        self.resourceName = resourceName; self.metadata = metadata; self.resourceNames = resourceNames
        self.bundle = bundle; self.boardIndex = boardIndex; self.machineIndex = machineIndex
    }

    public func resolvedResource(bundle customBundle: Bundle? = nil) throws -> (name: String, bundle: Bundle) {
        let bundle = customBundle ?? self.bundle
        var matches: [URL: String] = [:]
        for name in resourceNames {
            if let url = bundle.url(forResource: name, withExtension: "riv") { matches[url.standardizedFileURL] = name }
        }
        guard !matches.isEmpty else { throw RiveResourceError.missing(resourceName) }
        guard matches.count == 1, let name = matches.values.first else { throw RiveResourceError.ambiguous(resourceName) }
        return (name, bundle)
    }
    public var artboard: String? { boardIndex.map { metadata.artboards[$0].name } }
    public var machine: String? {
        guard let boardIndex, let machineIndex else { return nil }
        return metadata.artboards[boardIndex].machines[machineIndex].name
    }
    public var size: CGSize { metadata.artboards[boardIndex ?? 0].size }

    public func selecting(board index: Int) -> Self {
        .init(resourceName: resourceName, metadata: metadata, resourceNames: resourceNames, bundle: bundle,
              boardIndex: index, machineIndex: nil)
    }
    public func selecting(machine index: Int) -> Self {
        .init(resourceName: resourceName, metadata: metadata, resourceNames: resourceNames, bundle: bundle,
              boardIndex: boardIndex, machineIndex: index)
    }
}

public protocol RiveAssetSelection: Sendable {
    var selection: RiveSelection { get }
}

public protocol RiveAssetFileSelection: RiveAssetSelection {}

public extension RiveAssetSelection {
    var size: CGSize { selection.size }
    var metadata: RiveCatalogMetadata { selection.metadata }
    var resourceName: String { selection.resourceName }
    var artboardName: String? { selection.artboard }
    var stateMachineName: String? { selection.machine }
}
private enum RiveResourceError: LocalizedError {
    case missing(String), ambiguous(String)
    var errorDescription: String? {
        switch self {
        case .missing(let name): "Rive resource \(name).riv is not bundled."
        case .ambiguous(let name): "Multiple bundled resources match \(name).riv."
        }
    }
}

