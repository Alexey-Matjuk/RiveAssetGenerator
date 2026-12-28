import Foundation

/// Extract only explicit numeric equality comparisons leading directly to an animation.
/// Other graphs (blend states, nested machines, conditions without a numeric
/// comparison) still have their names inventoried; no route is guessed.
struct RouteCollector {
    func collect(_ rows: [MetadataRow], timelines: [RiveFileMetadata.Timeline],
                 artboardViewModelIndex: Int?, viewModels: [RiveFileMetadata.ViewModel]) throws -> RiveFileMetadata.StateMachine {
        var machine = RiveFileMetadata.StateMachine(name: rows[0].name ?? "")
        var layers: [[MetadataRow]] = []
        for row in rows.dropFirst() {
            if row.kind == .layer { layers.append([row]) }
            else if !layers.isEmpty { layers[layers.count - 1].append(row) }
        }
        for (layerIndex, layer) in layers.enumerated() {
            let label = layer[0].name ?? ""
            var states: [[MetadataRow]] = []
            for row in layer.dropFirst() {
                if row.kind == .layerState || row.kind == .animationState { states.append([row]) }
                else if !states.isEmpty { states[states.count - 1].append(row) }
            }
            for (sourceIndex, state) in states.enumerated() {
                var transitions: [[MetadataRow]] = []
                for row in state.dropFirst() {
                    if row.kind == .transition { transitions.append([row]) }
                    else if !transitions.isEmpty { transitions[transitions.count - 1].append(row) }
                }
                for transition in transitions {
                    let destination = transition[0].destination ?? -1
                    guard states.indices.contains(destination), states[destination][0].kind == .animationState else { continue }
                    let animation = states[destination][0].timeline ?? -1
                    // An authored animation state may intentionally have no animation.
                    // It supplies no direct route; never invent timeline zero.
                    guard animation >= 0 else { continue }
                    guard timelines.indices.contains(animation) else { throw RiveMetadataError("State points outside animation table") }
                    var numbers: [(Double, [Int]?, String?)] = [], triggers: [[Int]] = []
                    var triggerNames: [String?] = []
                    var numberPath: [Int]?, triggerPath: [Int]?, bindingType: MetadataRow.Kind?, conditionOperator: Int?
                    var numberName: String?, triggerName: String?
                    for row in transition.dropFirst() {
                        switch row.kind {
                        case .condition:
                            numberPath = nil; triggerPath = nil; bindingType = nil
                            numberName = nil; triggerName = nil
                            conditionOperator = row.operation ?? 0
                        case .numberBinding, .triggerBinding: bindingType = row.kind
                        case .dataBind:
                            if bindingType == .numberBinding {
                                numberPath = row.path
                                numberName = try directPropertyName(numberPath, binding: row, key: 636,
                                    type: "ViewModelPropertyNumber", modelIndex: artboardViewModelIndex, models: viewModels)
                            }
                            if bindingType == .triggerBinding {
                                triggerPath = row.path
                                triggerName = try directPropertyName(triggerPath, binding: row, key: 686,
                                    type: "ViewModelPropertyTrigger", modelIndex: artboardViewModelIndex, models: viewModels)
                            }
                            bindingType = nil
                        case .numberValue:
                            // opValue 0 is equal. Other comparison thresholds are not commands.
                            if conditionOperator == 0 { numbers.append((row.value ?? 0, numberPath, numberName)) }
                        case .triggerValue: if let triggerPath { triggers.append(triggerPath); triggerNames.append(triggerName) }
                        default: break
                        }
                    }
                    for (value, numberPath, numberName) in numbers {
                        machine.numericRoutes.append(.init(layer: label, layerIndex: layerIndex, sourceState: sourceIndex,
                            destinationState: destination, timelineIndex: animation, value: value,
                            numberBindingPath: numberPath, triggerBindingPaths: triggers,
                            numberPropertyName: numberName, triggerPropertyNames: triggerNames))
                    }
                }
            }
        }
        return machine
    }

    // The runtime's index-based binding starts with a model ID and ends with
    // a property ID. Only the direct authored root, without converter or
    // name-based/other binding flags, is supported here. Name-based and nested
    // paths remain raw inventory; names do not establish executable semantics.
    private func directPropertyName(_ path: [Int]?, binding: MetadataRow, key: Int, type: String,
                                    modelIndex: Int?, models: [RiveFileMetadata.ViewModel]) throws -> String? {
        guard let path, path.count == 2, path[0] == modelIndex,
              models.indices.contains(path[0]), binding.propertyKey == key,
              binding.flags == 0, binding.hasConverter != true else { return nil }
        let properties = models[path[0]].properties
        guard properties.indices.contains(path[1]) else { return nil }
        let property = properties[path[1]]
        guard property.type == type, !property.name.isEmpty, !property.name.contains("/"),
              properties.filter({ $0.name == property.name }).count == 1 else { return nil }
        return property.name
    }
}
