import Foundation
import RiveMetadata

/// Generated selection paths keep owner + indices, reusing the existing metadata.
/// The SDK receives names only after one complete path has selected its owning file.
enum SwiftSelectionEmitter {
    private struct Symbol {
        let name: String
        let identifier: String
        let index: Int
        let ambiguous: Bool

        func unavailable(_ owner: String, kind: String, indent: String) -> [String] {
            guard ambiguous || name.isEmpty else { return [] }
            let reason = name.isEmpty ? "Unnamed \(kind)" : "Duplicate \(kind) name \(name)"
            return ["\(indent)@available(*, unavailable, message: \(SwiftEmitter.literal("\(reason) in \(owner); use the metadata inventory instead.")))"]
        }
    }

    static func references(_ entries: [RiveCatalogEntry]) -> [String] {
        var artboards = ["", "struct RiveArtboardReference: Hashable, Sendable {", "    fileprivate let asset: RiveAsset", "    fileprivate let index: Int",
                         "    fileprivate var name: String { asset.metadata.artboards[index].name }",
                         "    var size: CGSize { asset.metadata.artboards[index].size }"]
        var machines = ["", "struct RiveStateMachineReference: Hashable, Sendable {", "    fileprivate let artboard: RiveArtboardReference", "    fileprivate let index: Int",
                        "    fileprivate var name: String { artboard.asset.metadata.artboards[artboard.index].stateMachines[index] }",
                        "    var size: CGSize { artboard.size }"]
        for (fileIndex, entry) in entries.enumerated() {
            // This prefix is already reserved by the catalog identifier allocator.
            let scope = "__riveMetadata_File\(fileIndex)"
            let file = ".`\(entry.identifier)`"
            let boards = symbols(entry.metadata.artboards.map(\.name))
            artboards += ["", "    static let `\(entry.identifier)` = \(scope)()", "    struct \(scope): Sendable {", "        fileprivate init() {}"]
            machines += ["", "    static let `\(entry.identifier)` = \(scope)()", "    struct \(scope): Sendable {", "        fileprivate init() {}"]
            for board in boards {
                let owner = "\(entry.resource).riv"
                let boardValue = ".init(asset: \(file), index: \(board.index))"
                artboards += board.unavailable(owner, kind: "artboard", indent: "        ")
                artboards.append("        var `\(board.identifier)`: RiveArtboardReference { \(boardValue) }")

                let boardScope = "__riveMetadata_Board\(board.index)"
                machines += board.unavailable(owner, kind: "artboard", indent: "        ")
                machines += ["        var `\(board.identifier)`: \(boardScope) { .init() }", "        struct \(boardScope): Sendable {", "            fileprivate init() {}"]
                for machine in symbols(entry.metadata.artboards[board.index].stateMachines.map(\.name)) {
                    machines += machine.unavailable("\(owner) / \(board.name)", kind: "state machine", indent: "            ")
                    machines.append("            var `\(machine.identifier)`: RiveStateMachineReference { .init(artboard: \(boardValue), index: \(machine.index)) }")
                }
                machines.append("        }")
            }
            artboards.append("    }")
            machines.append("    }")
        }
        return artboards + ["}"] + machines + ["}"]
    }

    static let runtimeOverloads = [
        "extension RiveRuntime.Rive {",
        "    @MainActor convenience init(_ asset: RiveAsset, worker: RiveRuntime.Worker, fit: RiveRuntime.Fit = .contain(alignment: .center), backgroundColor: RiveRuntime.Color = .init(red: 0, green: 0, blue: 0, alpha: 0)) async throws {",
        "        try await self.init(asset: asset, artboardName: nil, machineName: nil, worker: worker, fit: fit, backgroundColor: backgroundColor)",
        "    }", "",
        "    @MainActor convenience init(_ path: RiveArtboardReference, worker: RiveRuntime.Worker, fit: RiveRuntime.Fit = .contain(alignment: .center), backgroundColor: RiveRuntime.Color = .init(red: 0, green: 0, blue: 0, alpha: 0)) async throws {",
        "        try await self.init(asset: path.asset, artboardName: path.name, machineName: nil, worker: worker, fit: fit, backgroundColor: backgroundColor)",
        "    }", "",
        "    @MainActor convenience init(_ path: RiveStateMachineReference, worker: RiveRuntime.Worker, fit: RiveRuntime.Fit = .contain(alignment: .center), backgroundColor: RiveRuntime.Color = .init(red: 0, green: 0, blue: 0, alpha: 0)) async throws {",
        "        try await self.init(asset: path.artboard.asset, artboardName: path.artboard.name, machineName: path.name, worker: worker, fit: fit, backgroundColor: backgroundColor)",
        "    }", "",
        "    @MainActor private convenience init(asset: RiveAsset, artboardName: String?, machineName: String?, worker: RiveRuntime.Worker, fit: RiveRuntime.Fit, backgroundColor: RiveRuntime.Color) async throws {",
        "        let file = try await RiveRuntime.File(source: .local(asset), worker: worker)",
        "        let artboard = try await file.createArtboard(artboardName)",
        "        let machine = try await artboard.createStateMachine(machineName)",
        "        try await self.init(file: file, artboard: artboard, stateMachine: machine, fit: fit, backgroundColor: backgroundColor)",
        "    }",
        "}", "",
    ]

    /// Distinct authored names may normalize to the same Swift identifier.
    /// Disambiguate only within their owner; duplicate raw names cannot be
    /// reliably selected by the SDK, so expose an unavailable member instead.
    private static func symbols(_ names: [String]) -> [Symbol] {
        let counts = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
        var seenNames = Set<String>(), seenIdentifiers = Set<String>(), result: [Symbol] = []
        for (index, name) in names.enumerated() where seenNames.insert(name).inserted {
            let proposed = RiveCatalogBuilder.identifier(name)
            let reserved = ["self", "super", "init", "deinit", "subscript", "Self", "Type", "Protocol", "size"]
            let base = reserved.contains(proposed) ? proposed + "Ref" : proposed
            var identifier = base, suffix = 2
            while !seenIdentifiers.insert(identifier).inserted {
                identifier = "\(base)_\(suffix)"; suffix += 1
            }
            result.append(.init(name: name, identifier: identifier, index: index, ambiguous: counts[name, default: 0] > 1))
        }
        return result
    }
}
