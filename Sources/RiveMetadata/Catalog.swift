import Foundation

public struct RiveCatalogEntry: Codable, Equatable, Sendable {
    public let resource: String
    public let identifier: String
    public let metadata: RiveFileMetadata
    public let includesMetadata: Bool

    public init(resource: String, identifier: String, metadata: RiveFileMetadata, includesMetadata: Bool) {
        self.resource = resource; self.identifier = identifier; self.metadata = metadata
        self.includesMetadata = includesMetadata
    }
}

public struct RiveCatalogConfiguration: Codable, Equatable, Sendable {
    public var aliases: [String: String]
    public var includeMetadata: Bool

    public init(aliases: [String: String] = [:], includeMetadata: Bool = false) {
        self.aliases = aliases; self.includeMetadata = includeMetadata
    }

    private enum CodingKeys: String, CodingKey, CaseIterable {
        case aliases, includeMetadata
    }

    // A dynamic key container sees typos and unsupported keys instead of
    // silently dropping them, as a fixed enum-key decoder would.
    private struct AnyKey: CodingKey {
        let stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { return nil }
    }

    public init(from decoder: any Decoder) throws {
        let keys = try decoder.container(keyedBy: AnyKey.self).allKeys.map(\.stringValue)
        let unknown = Set(keys).subtracting(CodingKeys.allCases.map(\.rawValue))
        guard unknown.isEmpty else {
            throw RiveMetadataError("Unknown catalog configuration keys: \(unknown.sorted().joined(separator: ", "))")
        }
        let values = try decoder.container(keyedBy: CodingKeys.self)
        aliases = values.contains(.aliases) ? try values.decode([String: String].self, forKey: .aliases) : [:]
        includeMetadata = values.contains(.includeMetadata) ? try values.decode(Bool.self, forKey: .includeMetadata) : false
    }
}

public struct RiveCatalogBuilder: Sendable {
    private let reader: RiveMetadataReader
    public init() throws { reader = try .init() }

    public func build(files: [URL], configuration: RiveCatalogConfiguration = .init()) throws -> [RiveCatalogEntry] {
        var resources = Set<String>(), identifiers = Set<String>(), entries: [RiveCatalogEntry] = []
        let sorted = files.sorted { $0.deletingPathExtension().lastPathComponent < $1.deletingPathExtension().lastPathComponent }
        let aliases = configuration.aliases
        let explicit = aliases.values
        guard Set(explicit).count == explicit.count else { throw RiveMetadataError("Repeated configured identifiers") }
        for identifier in explicit {
            guard Self.validIdentifier(identifier), !Self.reserved(identifier) else {
                throw RiveMetadataError("Invalid or reserved configured identifier \(identifier)")
            }
            identifiers.insert(identifier)
        }
        for file in sorted {
            let resource = file.deletingPathExtension().lastPathComponent
            guard file.pathExtension.lowercased() == "riv", !resource.isEmpty, resources.insert(resource).inserted else {
                throw RiveMetadataError("Non-Rive or duplicate resource name: \(file.lastPathComponent)")
            }
            let identifier: String
            if let explicit = aliases[resource] { identifier = explicit }
            else {
                let proposed = Self.identifier(resource)
                let base = Self.reserved(proposed) ? proposed + "Asset" : proposed
                var candidate = base, suffix = 2
                while Self.reserved(candidate) || !identifiers.insert(candidate).inserted { candidate = "\(base)_\(suffix)"; suffix += 1 }
                identifier = candidate
            }
            do {
                let metadata = try reader.read(Data(contentsOf: file))
                let include = configuration.includeMetadata
                entries.append(.init(resource: resource, identifier: identifier,
                    metadata: include ? metadata : metadata.coreOnly(), includesMetadata: include))
            } catch {
                throw RiveMetadataError("\(file.lastPathComponent): \(error.localizedDescription)")
            }
        }
        let missing = Set(aliases.keys).subtracting(resources)
        guard missing.isEmpty else { throw RiveMetadataError("Configured resources missing: \(missing.sorted().joined(separator: ", "))") }
        return entries.sorted { $0.resource < $1.resource }
    }

    /// ASCII Swift/Kotlin-safe base; arbitrary Unicode and punctuation remain
    /// unchanged in the actual resource string. Explicit overrides resolve any
    /// API naming preference. Collisions get deterministic suffixes.
    public static func identifier(_ resource: String) -> String {
        var result = "", capitalize = false
        for scalar in resource.unicodeScalars {
            let value = scalar.value
            if (65...90).contains(value) || (97...122).contains(value) || (48...57).contains(value) {
                let symbol = String(scalar)
                result += capitalize && !result.isEmpty ? symbol.uppercased() : (result.isEmpty ? symbol.lowercased() : symbol)
                capitalize = false
            } else if value > 127 {
                result += "_u\(String(value, radix: 16))_"
                capitalize = false
            } else { capitalize = true }
        }
        if result.isEmpty { result = "asset" }
        if result.first?.isNumber == true { result = "asset" + result }
        return result
    }

    private static func validIdentifier(_ value: String) -> Bool {
        !value.allSatisfy { $0 == "_" } && value.range(of: "^[A-Za-z_][A-Za-z0-9_]*$", options: .regularExpression) != nil
    }

    // Shared names used by generated enum conformances, inventory accessors,
    // nested types, and private Swift emitter helpers. Keywords such as `class`
    // are escaped by each language emitter instead of silently changing them.
    private static func reserved(_ value: String) -> Bool {
        ["metadata", "size", "allCases", "rawValue", "hashValue", "hash", "description", "debugDescription",
         "Timeline", "Artboard", "Metadata", "StateMachine", "ViewModel", "Property", "EnumDefinition", "self", "Self", "super", "Type", "Protocol",
         "init", "deinit", "subscript", "Any"].contains(value) || value.hasPrefix("__riveMetadata_")
    }
}
