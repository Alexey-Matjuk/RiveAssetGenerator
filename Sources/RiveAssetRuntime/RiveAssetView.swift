import Foundation
import RiveAssetCore
import RiveRuntime

#if canImport(SwiftUI) && (canImport(UIKit) || canImport(AppKit))
import SwiftUI

public extension RiveBindingConfiguration {
    @MainActor
    func bind<Value>(_ key: KeyPath<Properties, RivePropertyKey<Value>>,
                     to binding: SwiftUI.Binding<Value>,
                     initialValue: RiveInitialValueSource = .binding) -> Self {
        adding(key, destination: .init(get: { binding.wrappedValue },
                                      set: { binding.wrappedValue = $0 },
                                      observe: nil), initialValue: initialValue)
    }

    @MainActor
    func bind(_ key: KeyPath<Properties, RivePropertyKey<Float>>,
              to binding: SwiftUI.Binding<Double>,
              initialValue: RiveInitialValueSource = .binding) -> Self {
        adding(key, destination: .init(get: { Float(binding.wrappedValue) },
                                      set: { binding.wrappedValue = Double($0) },
                                      observe: nil), initialValue: initialValue)
    }
}

/// The native view remains RiveRuntime.RiveUIView; the coordinator only owns
/// selection/loading and the single data-binding session for this mount.
@MainActor
public struct RiveAssetView: SwiftUI.View {
    private let plan: RiveBindingPlan
    private let worker: RiveWorkerSource
    @StateObject private var workerResolver = RiveWorkerResolver()
    private var fit: RiveRuntime.Fit
    private var backgroundColor: RiveRuntime.Color
    private var paused = false
    private var frameRate: RiveRuntime.FrameRate = .default
    private var delegate: RiveRuntime.RiveUIViewDelegate?
    private let onError: @MainActor (Error) -> Void

    public init<Selection: RiveAssetSelection>(
        _ selection: Selection, worker: RiveWorkerSource = .shared,
        fit: RiveRuntime.Fit = .contain(alignment: .center),
        backgroundColor: RiveRuntime.Color = .init(red: 0, green: 0, blue: 0, alpha: 0),
        delegate: RiveRuntime.RiveUIViewDelegate? = nil,
        onError: @escaping @MainActor (Error) -> Void = { NSLog("Rive asset: %@", $0.localizedDescription) }
    ) {
        self.init(plan: .init(selection: selection.selection), worker: worker, fit: fit,
                  backgroundColor: backgroundColor, delegate: delegate, onError: onError)
    }

    public init<Properties>(
        _ configuration: RiveBindingConfiguration<Properties>, worker: RiveWorkerSource = .shared,
        fit: RiveRuntime.Fit = .contain(alignment: .center),
        backgroundColor: RiveRuntime.Color = .init(red: 0, green: 0, blue: 0, alpha: 0),
        delegate: RiveRuntime.RiveUIViewDelegate? = nil,
        onError: @escaping @MainActor (Error) -> Void = { NSLog("Rive asset: %@", $0.localizedDescription) }
    ) {
        self.init(plan: configuration.plan, worker: worker, fit: fit,
                  backgroundColor: backgroundColor, delegate: delegate, onError: onError)
    }

    private init(plan: RiveBindingPlan, worker: RiveWorkerSource = .shared, fit: RiveRuntime.Fit,
                 backgroundColor: RiveRuntime.Color, delegate: RiveRuntime.RiveUIViewDelegate?,
                 onError: @escaping @MainActor (Error) -> Void) {
        self.plan = plan; self.worker = worker; self.fit = fit; self.backgroundColor = backgroundColor
        self.delegate = delegate; self.onError = onError
    }

    public func paused(_ value: Bool) -> Self {
        var copy = self; copy.paused = value; return copy
    }

    public func frameRate(_ value: RiveRuntime.FrameRate) -> Self {
        var copy = self; copy.frameRate = value; return copy
    }

    public var body: some SwiftUI.View {
        // Explicitly read bound SwiftUI values in body so their invalidation
        // reaches this view even though Binding is type-erased in the plan.
        for binding in plan.bindings { binding.track() }
        // A new update token does not change view identity; it makes the
        // committed update refresh destinations even when values are equal.
        // A different render selection uses a fresh native Metal surface; old
        // drawables cannot flash while the newly selected asset is loading.
        // Bound values/destinations, fit and playback are not mount identity.
        return RiveNativeBindingView(configuration: self, workerResolver: workerResolver, updateToken: UUID())
            .id(plan.mountID())
    }

    fileprivate func makeNativeView(coordinator: RiveNativeBindingView.Coordinator, resolver: RiveWorkerResolver) -> RiveRuntime.RiveUIView {
        let view = RiveRuntime.RiveUIView(rive: nil, delegate: delegate, isPaused: paused)
        updateNativeView(view, coordinator: coordinator, resolver: resolver)
        return view
    }

    fileprivate func updateNativeView(_ view: RiveRuntime.RiveUIView, coordinator: RiveNativeBindingView.Coordinator, resolver: RiveWorkerResolver) {
        view.delegate = delegate
        view.isPaused = paused
        view.frameRate = frameRate
        // A committed representable update refreshes Binding destinations even if
        // two different storage locations currently contain the same value.
        coordinator.session.update(plan, worker: worker, resolver: resolver, fit: fit, backgroundColor: backgroundColor,
            onRive: { [weak view] rive in
                view?.isHidden = rive == nil
                view?.rive = rive
            }, onError: onError)
    }
}

@MainActor
private struct RiveNativeBindingView {
    let configuration: RiveAssetView
    let workerResolver: RiveWorkerResolver
    let updateToken: UUID

    @MainActor final class Coordinator {
        let session = RiveWorkerSession()
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
}

#if canImport(UIKit)
import UIKit
extension RiveNativeBindingView: UIViewRepresentable {
    func makeUIView(context: Context) -> RiveRuntime.RiveUIView {
        configuration.makeNativeView(coordinator: context.coordinator, resolver: workerResolver)
    }

    func updateUIView(_ view: RiveRuntime.RiveUIView, context: Context) {
        configuration.updateNativeView(view, coordinator: context.coordinator, resolver: workerResolver)
    }

    static func dismantleUIView(_ view: RiveRuntime.RiveUIView, coordinator: RiveNativeBindingView.Coordinator) {
        view.delegate = nil
        coordinator.session.cancel()
        view.rive = nil
    }
}
#elseif canImport(AppKit)
import AppKit
extension RiveNativeBindingView: NSViewRepresentable {
    func makeNSView(context: Context) -> RiveRuntime.RiveUIView {
        configuration.makeNativeView(coordinator: context.coordinator, resolver: workerResolver)
    }

    func updateNSView(_ view: RiveRuntime.RiveUIView, context: Context) {
        configuration.updateNativeView(view, coordinator: context.coordinator, resolver: workerResolver)
    }

    static func dismantleNSView(_ view: RiveRuntime.RiveUIView, coordinator: RiveNativeBindingView.Coordinator) {
        view.delegate = nil
        coordinator.session.cancel()
        view.rive = nil
    }
}
#endif
#endif
