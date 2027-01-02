import Foundation
import SwiftUI
import RiveRuntime

/// Select the native worker once when a view is first created.
@MainActor
public enum RiveWorkerSource {
    case shared
    case custom(@MainActor () async throws -> Worker)

    public static func custom(_ worker: Worker) -> Self {
        .custom { worker }
    }

    private static let sharedWorker = RiveAsyncValue<Worker>()

    func resolve() async throws -> Worker {
        switch self {
        case .shared:
            return try await Self.sharedWorker.resolve { try await Worker() }
        case .custom(let create):
            return try await create()
        }
    }
}

/// A shared unstructured task is retained by its owner, not its waiters.
/// Cancellation of a mounted view must not cancel process-wide initialization.
@MainActor
final class RiveAsyncValue<Value: Sendable> {
    private var generation = 0
    private var task: Task<Value, Error>?
    private(set) var value: Value?

    func resolve(_ factory: @escaping @MainActor () async throws -> Value) async throws -> Value {
        if let value { return value }
        let pending = pendingTask(factory)
        let token = generation
        do {
            let resolved = try await pending.value
            guard token == generation else { throw CancellationError() }
            value = resolved
            task = nil
            return resolved
        } catch {
            if token == generation { task = nil }
            throw error
        }
    }

    private func pendingTask(_ factory: @escaping @MainActor () async throws -> Value) -> Task<Value, Error> {
        if let task { return task }
        generation += 1
        let pending = Task<Value, Error> { @MainActor in try await factory() }
        task = pending
        return pending
    }

    deinit { task?.cancel() }
}

enum RiveWorkerSourceError: LocalizedError, Equatable {
    case missingSource

    var errorDescription: String? { "Worker source must be captured before loading." }
}

/// Capture the source at the first mount, independent of later SwiftUI
/// value updates. The retained worker follows the lifetime of the outer view.
@MainActor
final class RiveWorkerResolver: ObservableObject {
    private var source: RiveWorkerSource?
    private let value = RiveAsyncValue<Worker>()

    func capture(_ source: RiveWorkerSource) {
        if self.source == nil { self.source = source }
    }

    var ready: Worker? { value.value }

    func resolve() async throws -> Worker {
        guard let source else { throw RiveWorkerSourceError.missingSource }
        return try await value.resolve { try await source.resolve() }
    }
}

/// The renderer session remains per mounted view. Waiters use latest
/// committed request after resolving a worker and cannot resurrect old views.
@MainActor
final class RiveWorkerSession {
    private struct Request {
        let plan: RiveBindingPlan
        let fit: Fit
        let backgroundColor: RiveRuntime.Color
        let onRive: @MainActor (Rive?) -> Void
        let onFailure: @MainActor (Error) -> Void
        let onDiagnostic: @MainActor (Error) -> Void
    }
    private let session = RiveAssetSession()
    private var pending: Request?
    private var generation = 0
    private var failedMount: RiveAssetMountID?
    private var waiting: Task<Void, Never>?

    func update(_ plan: RiveBindingPlan, worker source: RiveWorkerSource,
                resolver: RiveWorkerResolver, fit: Fit, backgroundColor: RiveRuntime.Color,
                onRive: @escaping @MainActor (Rive?) -> Void,
                onFailure: @escaping @MainActor (Error) -> Void,
                onDiagnostic: @escaping @MainActor (Error) -> Void) {
        resolver.capture(source)
        pending = .init(plan: plan, fit: fit, backgroundColor: backgroundColor,
                        onRive: onRive, onFailure: onFailure, onDiagnostic: onDiagnostic)
        if let worker = resolver.ready {
            apply(worker)
            return
        }
        guard waiting == nil, failedMount != plan.mountID() else { return }
        let token = generation
        waiting = Task { @MainActor [weak self] in
            do {
                guard !Task.isCancelled else { return }
                let worker = try await resolver.resolve()
                guard let self, generation == token, !Task.isCancelled else { return }
                waiting = nil
                apply(worker)
            } catch {
                guard let self, generation == token, !Task.isCancelled else { return }
                waiting = nil
                failedMount = pending?.plan.mountID()
                pending?.onFailure(error)
            }
        }
    }

    private func apply(_ worker: Worker) {
        guard let request = pending else { return }
        session.update(request.plan, worker: worker, fit: request.fit,
                       backgroundColor: request.backgroundColor,
                       onRive: request.onRive, onFailure: request.onFailure, onDiagnostic: request.onDiagnostic)
    }

    func cancel() {
        generation += 1
        waiting?.cancel(); waiting = nil
        pending = nil; failedMount = nil
        session.cancel()
    }

    deinit { waiting?.cancel() }
}
