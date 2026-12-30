import Foundation
import RiveMetadata

/// One generated resource tree. SDK-specific schema extensions are conditional;
/// resource names, metadata and concrete selections remain available without SDK.
enum SwiftBindingEmitter {
    private static let reserved: Set<String> = [
        "self", "Self", "super", "init", "deinit", "subscript", "Type", "Protocol",
        "selection", "viewModels", "viewModel", "size", "pathPrefix", "path", "rawValue",
        "allCases", "hashValue", "hash", "description", "invalid", "none",
        "metadata", "resourceName", "artboardName", "stateMachineName"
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

    static func emit(_ entries: [RiveCatalogEntry], candidates: [String: [String]]) -> [String] {
        var lines = ["", "public enum RiveAssets {"]
        var allocatedTypes = Set(entries.map(\.identifier))
        var extensions = [String](), platformExtensions = [String]()
        var allFiles = [String]()
        for (index, entry) in entries.enumerated() {
            let base = entry.identifier.prefix(1).uppercased() + entry.identifier.dropFirst() + "Asset"
            var type = base, suffix = 2
            while !allocatedTypes.insert(type).inserted { type = "\(base)_\(suffix)"; suffix += 1 }
            let member = "`\(entry.identifier)`"
            lines.append("    public static let \(member) = \(type)()")
            allFiles.append(member)
            extensions += ["", "public extension RiveAssetSelection where Self == RiveAssets.\(type) {",
                           "    static var \(member): Self { RiveAssets.\(member) }", "}"]
            let scoped = fileScope(entry, index: index, type: type, candidates: candidates[entry.resource, default: []])
            lines += scoped.lines
            platformExtensions += scoped.extensions
        }
        lines += ["", "    public static var allCases: [any RiveAssetFileSelection] { [\(allFiles.joined(separator: ", "))] }", "}"]
        lines += extensions
        lines += ["", "#if canImport(RiveAssetRuntime)",
                  ""]
        lines += platformExtensions
        lines += ["#endif", ""]
        return lines
    }

    private static func fileScope(_ entry: RiveCatalogEntry, index: Int, type: String, candidates: [String]) -> (lines: [String], extensions: [String]) {
        let file = entry.metadata
        let resource = SwiftEmitter.literal(entry.resource)
        let resourceNames = ([entry.resource] + candidates).map(SwiftEmitter.literal).joined(separator: ", ")
        let models = symbols(file.viewModels.map(\.name))
        // An artboard declares one primary binding schema. Do not infer that
        // any other file-local model is compatible with this artboard.
        func modelScope(_ index: Int?) -> String? {
            guard let index, file.viewModels.indices.contains(index),
                  !file.viewModels[index].isGlobal,
                  models.contains(where: { $0.index == index && $0.usable }) else { return nil }
            return "ModelSelection\(index)"
        }
        var extensions = [String]()
        func addBinding(_ scope: String?, qualified: String) {
            guard let scope else { return }
            extensions += ["", "extension RiveAssets.\(type)\(qualified): RiveAssetBindableSelection {",
                           "    public typealias Models = RiveAssets.\(type).\(scope)",
                           "    public var viewModels: Models { .init() }", "}"]
        }
        let defaultScope = modelScope(file.artboards.first?.viewModelIndex)
        var lines = ["", "    public struct \(type): RiveAssetFileSelection {",
                     "        fileprivate init() {}",
                     "        public var selection: RiveSelection {",
                     "            .init(resourceName: \(resource), metadata: __RiveCatalogInventory.file\(index), resourceNames: [\(resourceNames)], bundle: __riveResourceBundle)",
                     "        }"]
        addBinding(defaultScope, qualified: "")

        for board in symbols(file.artboards.map(\.name)) {
            let item = file.artboards[board.index]
            let scope = "Artboard\(board.index)"
            let primary = modelScope(item.viewModelIndex)
            lines += unavailable(board, indent: "        ", kind: "artboard")
            lines += ["        public var `\(board.name)`: \(scope) { .init() }",
                      "        public struct \(scope): RiveAssetSelection {", "            fileprivate init() {}",
                      "            public var selection: RiveSelection {",
                      "                \(type)().selection.selecting(board: \(board.index))",
                      "            }"]
            addBinding(primary, qualified: ".\(scope)")
            for machine in symbols(item.stateMachines.map(\.name)) {
                let machineScope = "Machine\(machine.index)"
                lines += unavailable(machine, indent: "            ", kind: "state machine")
                lines += ["            public var `\(machine.name)`: \(machineScope) { .init() }",
                          "            public struct \(machineScope): RiveAssetSelection {", "                fileprivate init() {}",
                          "                public var selection: RiveSelection {",
                          "                    \(scope)().selection.selecting(machine: \(machine.index))",
                          "                }"]
                addBinding(primary, qualified: ".\(scope).\(machineScope)")
                lines.append("            }")
            }
            lines.append("        }")
        }

        lines += ["        #if canImport(RiveAssetRuntime)"]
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
                case "ViewModelPropertyTrigger": output = ("RiveTriggerKey", ".trigger(path(\(name)))")
                case "ViewModelPropertyNumber": output = ("RivePropertyKey<Float>", ".number(path(\(name)))")
                case "ViewModelPropertyString": output = ("RivePropertyKey<String>", ".string(path(\(name)))")
                case "ViewModelPropertyBoolean": output = ("RivePropertyKey<Bool>", ".boolean(path(\(name)))")
                case "ViewModelPropertyColor": output = ("RivePropertyKey<RiveColor>", ".color(path(\(name)))")
                case "ViewModelPropertyEnumCustom":
                    if let ei = property.enumIndex, file.enums.indices.contains(ei), !file.enums[ei].cases.isEmpty {
                        output = ("RivePropertyKey<Enum\(ei)>", ".enumeration(path(\(name)))")
                    } else { output = nil }
                case "ViewModelPropertyViewModel":
                    if let mi = property.viewModelIndex, file.viewModels.indices.contains(mi) {
                        output = ("Model\(mi)Properties", ".init(pathPrefix: path(\(name)) + \"/\")")
                    } else { output = nil }
                default: output = nil // Unsupported non-scalar properties use the native SDK.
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
        return (lines + ["        #endif", "    }"], extensions)
    }
}
