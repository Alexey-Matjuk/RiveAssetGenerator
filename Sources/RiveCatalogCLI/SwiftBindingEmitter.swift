import Foundation
import RiveMetadata

/// Additive API. The existing RiveAsset enum, selection references and stock SDK
/// overloads are intentionally unchanged. Each generated concrete asset scope
/// carries only that file's models and each model carries its own property keys.
enum SwiftBindingEmitter {
    private static let reserved: Set<String> = [
        "self", "Self", "super", "init", "deinit", "subscript", "Type", "Protocol",
        "selection", "viewModels", "viewModel", "size", "pathPrefix", "path", "rawValue",
        "allCases", "hashValue", "hash", "description", "invalid", "none"
    ]

    private struct Symbol {
        let raw: String
        let name: String
        let index: Int
        let usable: Bool
    }

    private static func symbols(_ names: [String], paths: Bool = false) -> [Symbol] {
        let counts = Dictionary(grouping: names, by: { $0 }).mapValues(\.count)
        var seenNames = Set<String>(), allocated = Set<String>()
        return names.enumerated().compactMap { index, raw in
            guard seenNames.insert(raw).inserted else { return nil }
            let proposed = RiveCatalogBuilder.identifier(raw)
            let base = reserved.contains(proposed) ? proposed + "Ref" : proposed
            var name = base, suffix = 2
            while !allocated.insert(name).inserted { name = "\(base)_\(suffix)"; suffix += 1 }
            return Symbol(raw: raw, name: name, index: index, usable: !raw.isEmpty &&
                          counts[raw] == 1 && (!paths || !raw.contains("/")))
        }
    }

    private static func unavailable(_ symbol: Symbol, indent: String, kind: String) -> [String] {
        symbol.usable ? [] : ["\(indent)@available(*, unavailable, message: \(SwiftEmitter.literal("Cannot uniquely address this \(kind): \(symbol.raw)")))"]
    }

    static func emit(_ entries: [RiveCatalogEntry]) -> [String] {
        var lines = ["", "#if canImport(RiveRuntime) && canImport(Observation)",
                     "import RiveRuntime", "import Observation", "", SwiftBindingSupport.source, "",
                     "public enum RiveAssets {"]
        var allocatedTypes = Set(entries.map(\.identifier))
        for entry in entries {
            let base = entry.identifier.prefix(1).uppercased() + entry.identifier.dropFirst() + "Asset"
            var type = base, suffix = 2
            while !allocatedTypes.insert(type).inserted { type = "\(base)_\(suffix)"; suffix += 1 }
            lines.append("    public static let `\(entry.identifier)` = \(type)()")
            lines += fileScope(entry, type: type)
        }
        lines += ["}", "", SwiftBindingViews.source, "", SwiftUIKitEmitter.source, "#endif", ""]
        return lines
    }

    private static func fileScope(_ entry: RiveCatalogEntry, type: String) -> [String] {
        let file = entry.metadata
        let resource = SwiftEmitter.literal(entry.resource)
        let models = symbols(file.viewModels.map(\.name))
        // An artboard declares one primary binding schema. Do not infer that
        // any other file-local model is compatible with this artboard.
        func modelScope(_ index: Int?) -> String? {
            guard let index, file.viewModels.indices.contains(index),
                  !file.viewModels[index].isGlobal,
                  models.contains(where: { $0.index == index && $0.usable }) else { return nil }
            return "ModelSelection\(index)"
        }
        func conformance(_ scope: String?) -> String {
            scope == nil ? "RiveAssetSelection" : "RiveAssetBindableSelection"
        }
        func bindingMembers(_ scope: String?, indent: String) -> [String] {
            guard let scope else { return [] }
            return ["\(indent)public typealias Models = \(scope)",
                    "\(indent)public var viewModels: Models { .init() }"]
        }
        let defaultScope = modelScope(file.artboards.first?.viewModelIndex)
        var lines = ["", "    public struct \(type): \(conformance(defaultScope)) {",
                     "        fileprivate init() {}",
                     "        public var selection: RiveSelection {",
                     "            .init(identity: \(resource), artboard: nil, machine: nil, source: { try RiveRuntime.Source.local(.`\(entry.identifier)`) }, size: CGSize(width: \(file.artboards[0].width), height: \(file.artboards[0].height)))",
                     "        }"]
        lines += bindingMembers(defaultScope, indent: "        ")

        for board in symbols(file.artboards.map(\.name)) {
            let item = file.artboards[board.index]
            let scope = "Artboard\(board.index)"
            let primary = modelScope(item.viewModelIndex)
            lines += unavailable(board, indent: "        ", kind: "artboard")
            lines += ["        public var `\(board.name)`: \(scope) { .init() }",
                      "        public struct \(scope): \(conformance(primary)) {", "            fileprivate init() {}",
                      "            public var selection: RiveSelection {",
                      "                .init(identity: \(resource), artboard: \(SwiftEmitter.literal(item.name)), machine: nil, source: { try RiveRuntime.Source.local(.`\(entry.identifier)`) }, size: CGSize(width: \(item.width), height: \(item.height)))",
                      "            }"]
            lines += bindingMembers(primary, indent: "            ")
            for machine in symbols(item.stateMachines.map(\.name)) {
                let machineScope = "Machine\(machine.index)"
                lines += unavailable(machine, indent: "            ", kind: "state machine")
                lines += ["            public var `\(machine.name)`: \(machineScope) { .init() }",
                          "            public struct \(machineScope): \(conformance(primary)) {", "                fileprivate init() {}",
                          "                public var selection: RiveSelection {",
                          "                    .init(identity: \(resource), artboard: \(SwiftEmitter.literal(item.name)), machine: \(SwiftEmitter.literal(machine.raw)), source: { try RiveRuntime.Source.local(.`\(entry.identifier)`) }, size: CGSize(width: \(item.width), height: \(item.height)))",
                          "                }"]
                lines += bindingMembers(primary, indent: "                ")
                lines.append("            }")
            }
            lines.append("        }")
        }

        let associated = Set(file.artboards.compactMap(\.viewModelIndex))
        for model in models where associated.contains(model.index) && modelScope(model.index) != nil {
            let item = file.viewModels[model.index]
            let i = model.index
            lines += ["", "        public struct ModelSelection\(i) {", "            fileprivate init() {}",
                      "            public var `\(model.name)`: RiveModel<Model\(i)Properties, Model\(i)Instances> {",
                      "                .init(name: \(SwiftEmitter.literal(model.raw)), properties: .init(pathPrefix: \"\"), instances: .init(), hasDefault: \(item.instances.contains(where: \.isDefault)))",
                      "            }", "        }"]
        }

        for (i, item) in file.viewModels.enumerated() {
            lines += ["", "        public struct Model\(i)Instances {", "            fileprivate init() {}"]
            for preset in symbols(item.instances.map(\.name)) {
                lines += unavailable(preset, indent: "            ", kind: "instance")
                lines.append("            public var `\(preset.name)`: RivePreset { .init(name: \(SwiftEmitter.literal(preset.raw))) }")
            }
            lines += ["        }", "", "        public struct Model\(i)Properties {",
                      "            fileprivate let pathPrefix: String",
                      "            fileprivate func path(_ name: String) -> String { pathPrefix + name }"]
            for symbol in symbols(item.properties.map(\.name), paths: true) {
                let property = item.properties[symbol.index]
                let name = SwiftEmitter.literal(symbol.raw)
                let output: (type: String, expression: String)?
                switch property.type {
                case "ViewModelPropertyNumber": output = ("RivePropertyKey<Float>", ".number(path(\(name)))")
                case "ViewModelPropertyString": output = ("RivePropertyKey<String>", ".string(path(\(name)))")
                case "ViewModelPropertyBoolean": output = ("RivePropertyKey<Bool>", ".boolean(path(\(name)))")
                case "ViewModelPropertyColor": output = ("RivePropertyKey<RiveRuntime.Color>", ".color(path(\(name)))")
                case "ViewModelPropertyEnumCustom":
                    if let ei = property.enumIndex, file.enums.indices.contains(ei), !file.enums[ei].cases.isEmpty {
                        output = ("RivePropertyKey<Enum\(ei)>", ".enumeration(path(\(name)))")
                    } else { output = nil }
                case "ViewModelPropertyViewModel":
                    if let mi = property.viewModelIndex, file.viewModels.indices.contains(mi) {
                        output = ("Model\(mi)Properties", ".init(pathPrefix: path(\(name)) + \"/\")")
                    } else { output = nil }
                default: output = nil // Event/non-scalar properties use native SDK, not two-way value state.
                }
                guard let output else { continue }
                lines += unavailable(symbol, indent: "            ", kind: "property path")
                lines.append("            public var `\(symbol.name)`: \(output.type) { \(output.expression) }")
            }
            lines.append("        }")
        }
        for (i, item) in file.enums.enumerated() where !item.cases.isEmpty {
            lines += ["", "        public enum Enum\(i): String, CaseIterable, Sendable {"]
            // The SDK speaks raw enum keys; labels are presentation only.
            for symbol in symbols(item.cases) {
                lines.append("            case `\(symbol.name)` = \(SwiftEmitter.literal(symbol.raw))")
            }
            lines.append("        }")
        }
        return lines + ["    }"]
    }
}
