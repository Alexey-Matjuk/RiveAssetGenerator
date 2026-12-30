import Foundation
import RiveAssetCore
import RiveRuntime

public extension RiveSelection {
    func source(bundle: Bundle? = nil) throws -> RiveRuntime.Source {
        let resource = try resolvedResource(bundle: bundle)
        return .local(resource.name, resource.bundle)
    }
}

public extension RiveRuntime.Source {
    static func local<S: RiveAssetFileSelection>(_ asset: S, bundle: Bundle? = nil) throws -> Self {
        try asset.selection.source(bundle: bundle)
    }
}

public extension RiveRuntime.Rive {
    @MainActor convenience init<S: RiveAssetSelection>(_ path: S, worker: RiveRuntime.Worker,
        fit: Fit = .contain(alignment: .center), backgroundColor: RiveRuntime.Color = .init(red: 0, green: 0, blue: 0, alpha: 0)) async throws {
        let file = try await RiveRuntime.File(source: path.selection.source(), worker: worker)
        let artboard = try await file.createArtboard(path.selection.artboard)
        let machine = try await artboard.createStateMachine(path.selection.machine)
        try await self.init(file: file, artboard: artboard, stateMachine: machine, fit: fit, backgroundColor: backgroundColor)
    }
}

/// The asynchronous preparation stage for a Rive asset view. A ready view's
/// subsequent binding/renderer errors are diagnostics, not new load failures.
public enum RiveAssetLoadState {
    case loading
    case ready
    case failed(Error)
}
