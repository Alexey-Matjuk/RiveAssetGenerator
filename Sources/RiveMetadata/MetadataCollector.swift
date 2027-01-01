import Foundation

struct MetadataCollector {
    func collect(_ rows: [MetadataRow], major: Int, minor: Int, unknown: [Int]) throws -> RiveFileMetadata {
        var artboards: [RiveFileMetadata.Artboard] = []
        var viewModels: [RiveFileMetadata.ViewModel] = []
        var enums: [RiveFileMetadata.EnumDefinition] = []
        var customEnumIndex: Int?
        for row in rows {
            switch row.kind {
            case .viewModel:
                viewModels.append(.init(name: row.name ?? "", isGlobal: row.isGlobal ?? false))
            case .artboard:
                guard let width = row.width, let height = row.height,
                      width.isFinite, height.isFinite, width >= 0, height >= 0 else {
                    throw RiveMetadataError("Missing or invalid artboard dimensions")
                }
                let model = row.viewModel
                artboards.append(.init(name: row.name ?? "", width: width, height: height, viewModelIndex: model))
            case .timeline:
                guard let index = artboards.indices.last else { throw RiveMetadataError("Timeline before artboard") }
                artboards[index].timelines.append(try timeline(row))
            case .machine:
                guard let index = artboards.indices.last else { throw RiveMetadataError("State machine before artboard") }
                artboards[index].stateMachines.append(.init(name: row.name ?? ""))
            case .viewModelProperty:
                if let model = viewModels.indices.last {
                    viewModels[model].properties.append(.init(name: row.name ?? "", type: row.propertyType ?? "unknown",
                        viewModelIndex: row.viewModel, enumIndex: row.enumIndex))
                }
            case .viewModelInstance:
                // The instance owns an explicit model ID; file-level records
                // can be interleaved and need not follow their owner.
                if let model = row.viewModel, viewModels.indices.contains(model) {
                    let index = viewModels[model].instances.count
                    // The pinned runtime defines defaultInstance() as the
                    // first listed instance. Blank and absent lists differ.
                    viewModels[model].instances.append(.init(name: row.name ?? "", index: index, isDefault: index == 0))
                }
            case .dataEnum:
                enums.append(.init(name: row.name ?? ""))
                // DataEnumValue::import associates values only with a
                // DataEnumCustom importer, never the bare enum base.
                if row.enumIsCustom == true { customEnumIndex = enums.indices.last }
            case .dataEnumCase:
                if let index = customEnumIndex {
                    enums[index].cases.append(row.name ?? "")
                }
            }
        }
        guard !artboards.isEmpty else { throw RiveMetadataError("No artboards in Rive file") }
        return .init(majorVersion: major, minorVersion: minor, artboards: artboards, unknownObjectTypes: unknown,
                     viewModels: viewModels, enums: enums)
    }

    private func timeline(_ row: MetadataRow) throws -> RiveFileMetadata.Timeline {
        let name = row.name ?? ""
        let frames = row.frames ?? 60, fps = row.fps ?? 60
        let speed = row.speed ?? 1
        let loop = row.loop ?? 0
        guard let mode = RiveFileMetadata.Timeline.LoopMode(rawValue: loop), frames >= 0, fps > 0, speed.isFinite, speed != 0 else {
            throw RiveMetadataError("Unsupported timing or loop mode of timeline \(name)")
        }
        let start = row.workStart, end = row.workEnd
        if start != nil || end != nil {
            guard let start, let end, start >= 0, end >= start, end <= frames else {
                throw RiveMetadataError("Invalid work area of timeline \(name)")
            }
        }
        return .init(name: name, frames: frames, fps: fps, speed: speed, loopMode: mode, workStart: start, workEnd: end)
    }
}
