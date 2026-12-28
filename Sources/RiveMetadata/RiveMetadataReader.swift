import Foundation
import RiveRuntimeC

/// Authored metadata, decoded by the pinned official Rive C++ object reader.
/// No artboard instances, renderer, script VM or external asset loader are created.
public struct RiveMetadataReader: Sendable {
    public init() throws {}

    public func read(_ data: Data) throws -> RiveFileMetadata {
        let result = data.withUnsafeBytes {
            rive_metadata_read($0.bindMemory(to: UInt8.self).baseAddress, $0.count)
        }
        defer {
            rive_metadata_free(result.json)
            rive_metadata_free(result.error)
        }
        guard let bytes = result.json else {
            throw RiveMetadataError(result.error.map { String(cString: $0) } ?? "Failed to read Rive metadata")
        }
        let native: NativeMetadata
        do {
            native = try JSONDecoder().decode(NativeMetadata.self,
                from: Data(bytes: bytes, count: result.jsonLength))
        } catch {
            throw RiveMetadataError("Invalid metadata from Rive runtime: \(error.localizedDescription)")
        }
        return try MetadataCollector().collect(native.rows, major: native.major,
                                               minor: native.minor, unknown: native.unknown)
    }
}

// Internal ABI transport. The official runtime provides typed getters; the
// catalog owns the grouping and public metadata semantics, not serialization.
struct NativeMetadata: Decodable {
    let major: Int
    let minor: Int
    let rows: [MetadataRow]
    let unknown: [Int]
}

struct MetadataRow: Decodable {
    enum Kind: String, Decodable {
        case artboard, timeline, machine, layer, animationState, layerState, transition
        case viewModel, viewModelProperty, condition, numberBinding, triggerBinding
        case dataBind, numberValue, triggerValue
    }

    let kind: Kind
    let name: String?
    let width: Double?
    let height: Double?
    let viewModel: Int?
    let frames: Int?
    let fps: Int?
    let speed: Double?
    let loop: Int?
    let workStart: Int?
    let workEnd: Int?
    let timeline: Int?
    let destination: Int?
    let propertyType: String?
    let operation: Int?
    let propertyKey: Int?
    let flags: Int?
    let hasConverter: Bool?
    let path: [Int]?
    let value: Double?
}
