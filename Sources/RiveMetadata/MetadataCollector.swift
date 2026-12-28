import Foundation

struct MetadataCollector {
    func collect(_ rows: [MetadataRow], major: Int, minor: Int, unknown: [Int]) throws -> RiveFileMetadata {
        var artboards: [RiveFileMetadata.Artboard] = []
        var viewModels: [RiveFileMetadata.ViewModel] = []
        var machineRows: [MetadataRow] = []
        func finishMachine() throws {
            guard !machineRows.isEmpty, let index = artboards.indices.last else { return }
            let machine = try RouteCollector().collect(machineRows,
                timelines: artboards[index].timelines,
                artboardViewModelIndex: artboards[index].viewModelIndex, viewModels: viewModels)
            artboards[index].stateMachines.append(machine)
            machineRows.removeAll(keepingCapacity: true)
        }
        for row in rows {
            switch row.kind {
            case .viewModel:
                viewModels.append(.init(name: row.name ?? ""))
            case .artboard:
                try finishMachine()
                guard let width = row.width, let height = row.height,
                      width.isFinite, height.isFinite, width >= 0, height >= 0 else {
                    throw RiveMetadataError("Missing or invalid artboard dimensions")
                }
                let model = row.viewModel
                artboards.append(.init(name: row.name ?? "", width: width, height: height, viewModelIndex: model))
            case .timeline:
                try finishMachine()
                guard let index = artboards.indices.last else { throw RiveMetadataError("Timeline before artboard") }
                artboards[index].timelines.append(try timeline(row))
            case .machine:
                try finishMachine()
                guard !artboards.isEmpty else { throw RiveMetadataError("State machine before artboard") }
                machineRows.append(row)
            default:
                if row.kind == .viewModelProperty, let model = viewModels.indices.last {
                    viewModels[model].properties.append(.init(name: row.name ?? "", type: row.propertyType ?? "unknown"))
                } else if !machineRows.isEmpty {
                    machineRows.append(row)
                }
            }
        }
        try finishMachine()
        guard !artboards.isEmpty else { throw RiveMetadataError("No artboards in Rive file") }
        return .init(majorVersion: major, minorVersion: minor, artboards: artboards, unknownObjectTypes: unknown, viewModels: viewModels)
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
