import Foundation
import RiveAssetCore
import RiveRuntime

#if canImport(SwiftUI) && (canImport(UIKit) || canImport(AppKit))
import SwiftUI
import OSLog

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

private struct RiveFrameRateKey: EnvironmentKey {
    static let defaultValue: RiveRuntime.FrameRate = .default
}
private struct RivePausedKey: EnvironmentKey {
    static let defaultValue = false
}
private struct RiveReducedMotionKey: EnvironmentKey {
    static let defaultValue = false
}
public extension EnvironmentValues {
    var riveFrameRate: RiveRuntime.FrameRate {
        get { self[RiveFrameRateKey.self] }
        set { self[RiveFrameRateKey.self] = newValue }
    }
    var rivePaused: Bool {
        get { self[RivePausedKey.self] }
        set { self[RivePausedKey.self] = newValue }
    }
    var riveRespectReducedMotion: Bool {
        get { self[RiveReducedMotionKey.self] }
        set { self[RiveReducedMotionKey.self] = newValue }
    }
}
public extension SwiftUI.View {
    func riveFrameRate(_ value: RiveRuntime.FrameRate) -> some View { environment(\.riveFrameRate, value) }
    func rivePaused(_ value: Bool = true) -> some View { environment(\.rivePaused, value) }
    func riveRespectReducedMotion(_ value: Bool = true) -> some View {
        environment(\.riveRespectReducedMotion, value)
    }
}

struct RivePlaybackPolicy {
    static func paused(local: Bool?, inherited: Bool, respectReducedMotion: Bool?,
                       inheritedPolicy: Bool, accessibilityReduceMotion: Bool) -> Bool {
        (local ?? inherited) || ((respectReducedMotion ?? inheritedPolicy) && accessibilityReduceMotion)
    }
}

/// The native Rive renderer is owned by the official SDK's synchronous
/// representable. A separate zero-sized lifecycle bridge commits our async
/// session, including same-value binding destination changes.
@MainActor
public struct RiveAssetView: SwiftUI.View {
    fileprivate let plan: RiveBindingPlan
    fileprivate let worker: RiveWorkerSource
    @StateObject private var workerResolver = RiveWorkerResolver()
    @Environment(\.riveFrameRate) private var inheritedFrameRate
    @Environment(\.rivePaused) private var inheritedPaused
    @Environment(\.riveRespectReducedMotion) private var inheritedPolicy
    @Environment(\.accessibilityReduceMotion) private var accessibilityReduceMotion

    fileprivate var nativeFit: RiveRuntime.Fit
    fileprivate var nativeBackground: RiveRuntime.Color
    fileprivate var localPaused: Bool?
    fileprivate var localFrameRate: RiveRuntime.FrameRate?
    fileprivate var localReducedMotion: Bool?
    fileprivate var isResizable = false
    fileprivate var delegate: RiveRuntime.RiveUIViewDelegate?
    fileprivate let onError: @MainActor (Error) -> Void
    fileprivate var failure: (@MainActor (Error) -> Void)?
    fileprivate var diagnostic: (@MainActor (Error) -> Void)?
    fileprivate var loadStateChange: (@MainActor (RiveAssetLoadState) -> Void)?
    fileprivate var loadingPlaceholder: @MainActor () -> AnyView = { AnyView(SwiftUI.Color.clear) }
    fileprivate var keyboardRequested = false
    fileprivate var keyboardResult: (@MainActor (RiveRuntime.RiveUIViewRepresentable.KeyboardResponderAction, Bool) -> Void)?
    #if canImport(UIKit)
    fileprivate var nativeSemantics = RiveUIView.Constants.Defaults.semantics
    #endif

    public init<Selection: RiveAssetSelection>(
        _ selection: Selection, worker: RiveWorkerSource = .shared,
        fit: RiveRuntime.Fit = .contain(alignment: .center),
        backgroundColor: RiveRuntime.Color = .init(red: 0, green: 0, blue: 0, alpha: 0),
        delegate: RiveRuntime.RiveUIViewDelegate? = nil,
        onError: @escaping @MainActor (Error) -> Void = { error in
            Logger(subsystem: "TypeRive", category: "Runtime").error("Rive asset: \(error.localizedDescription)")
        }
    ) {
        self.init(plan: .init(selection: selection.selection), worker: worker, fit: fit,
                  backgroundColor: backgroundColor, delegate: delegate, onError: onError)
    }

    public init<Properties>(
        _ configuration: RiveBindingConfiguration<Properties>, worker: RiveWorkerSource = .shared,
        fit: RiveRuntime.Fit = .contain(alignment: .center),
        backgroundColor: RiveRuntime.Color = .init(red: 0, green: 0, blue: 0, alpha: 0),
        delegate: RiveRuntime.RiveUIViewDelegate? = nil,
        onError: @escaping @MainActor (Error) -> Void = { error in
            Logger(subsystem: "TypeRive", category: "Runtime").error("Rive asset: \(error.localizedDescription)")
        }
    ) {
        self.init(plan: configuration.plan, worker: worker, fit: fit,
                  backgroundColor: backgroundColor, delegate: delegate, onError: onError)
    }

    private init(plan: RiveBindingPlan, worker: RiveWorkerSource, fit: RiveRuntime.Fit,
                 backgroundColor: RiveRuntime.Color, delegate: RiveRuntime.RiveUIViewDelegate?,
                 onError: @escaping @MainActor (Error) -> Void) {
        self.plan = plan; self.worker = worker; nativeFit = fit; nativeBackground = backgroundColor
        self.delegate = delegate; self.onError = onError
    }

    public var size: CGSize { plan.selection.size }

    public func resizable(_ value: Bool = true) -> Self {
        var copy = self; copy.isResizable = value; return copy
    }

    public func fit(_ value: RiveRuntime.Fit) -> Self {
        var copy = self; copy.nativeFit = value; return copy
    }

    public func backgroundColor(_ value: RiveRuntime.Color) -> Self {
        var copy = self; copy.nativeBackground = value; return copy
    }

    public func paused(_ value: Bool = true) -> Self {
        var copy = self; copy.localPaused = value; return copy
    }

    public func frameRate(_ value: RiveRuntime.FrameRate) -> Self {
        var copy = self; copy.localFrameRate = value; return copy
    }

    public func respectReducedMotion(_ value: Bool = true) -> Self {
        var copy = self; copy.localReducedMotion = value; return copy
    }

    #if canImport(UIKit)
    public func semantics(_ value: RiveRuntime.Semantics) -> Self {
        var copy = self; copy.nativeSemantics = value; return copy
    }
    #endif

    public func keyboardFocused(
        _ requested: Bool,
        onResult: (@MainActor (RiveRuntime.RiveUIViewRepresentable.KeyboardResponderAction, Bool) -> Void)? = nil
    ) -> Self {
        var copy = self; copy.keyboardRequested = requested; copy.keyboardResult = onResult; return copy
    }

    public func placeholder<Content: SwiftUI.View>(@ViewBuilder _ content: @escaping @MainActor () -> Content) -> Self {
        var copy = self; copy.loadingPlaceholder = { AnyView(content()) }; return copy
    }

    public func onFailure(_ callback: @escaping @MainActor (Error) -> Void) -> Self {
        var copy = self; copy.failure = callback; return copy
    }

    public func onDiagnostic(_ callback: @escaping @MainActor (Error) -> Void) -> Self {
        var copy = self; copy.diagnostic = callback; return copy
    }

    public func onLoadStateChange(_ callback: @escaping @MainActor (RiveAssetLoadState) -> Void) -> Self {
        var copy = self; copy.loadStateChange = callback; return copy
    }

    public var body: some SwiftUI.View {
        for binding in plan.bindings { binding.track() }
        let paused = RivePlaybackPolicy.paused(local: localPaused, inherited: inheritedPaused,
            respectReducedMotion: localReducedMotion, inheritedPolicy: inheritedPolicy,
            accessibilityReduceMotion: accessibilityReduceMotion)
        let mounted = RiveAssetMountView(configuration: self, workerResolver: workerResolver,
            paused: paused, frameRate: localFrameRate ?? inheritedFrameRate)
            .id(plan.mountID())
        // Keep one mount identity even when the layout mode changes.
        return mounted.modifier(RiveNaturalLayout(size: size, resizable: isResizable))
    }
}

/// A stable modifier (not conditional child branches) prevents a layout-mode
/// change from tearing down the mounted view. The preferred dimensions supply
/// an authored ideal size even on the iOS 14 SwiftUI layout engine.
private struct RiveNaturalLayout: ViewModifier {
    let size: CGSize
    let resizable: Bool
    func body(content: Content) -> some View {
        content.frame(minWidth: resizable ? 0 : size.width, idealWidth: size.width,
                      maxWidth: resizable ? .infinity : size.width,
                      minHeight: resizable ? 0 : size.height, idealHeight: size.height,
                      maxHeight: resizable ? .infinity : size.height)
    }
}

@MainActor
final class RivePresentationState: ObservableObject {
    enum Content {
        case loading
        case ready(Rive)
        case failed(Error)
    }

    @Published private(set) var content: Content = .loading
    private var owner: UUID?
    private var contentOwner: UUID?
    private var revision = 0
    private var reportedLoading = false
    private(set) var relay: RiveDelegateRelay?
    weak var delegate: RiveRuntime.RiveUIViewDelegate?
    var failure: (@MainActor (Error) -> Void)?
    var diagnostic: (@MainActor (Error) -> Void)?
    var loadStateChange: (@MainActor (RiveAssetLoadState) -> Void)?

    var visibleContent: Content {
        guard let owner, contentOwner == owner else { return .loading }
        return content
    }

    func claim(_ owner: UUID) {
        self.owner = owner
        revision += 1
        reportedLoading = false
        relay = RiveDelegateRelay(presentation: self, owner: owner)
    }

    func isOwner(_ token: UUID) -> Bool { owner == token }

    func publish(_ value: Content, owner: UUID) {
        guard isOwner(owner) else { return }
        revision += 1
        let token = revision
        // make/update may synchronously signal loading; never mutate a
        // published SwiftUI value while its representable is updating.
        Task { @MainActor [weak self] in
            guard let self, self.isOwner(owner), self.revision == token else { return }
            let oldOwner = contentOwner
            contentOwner = owner
            switch value {
            case .loading:
                if oldOwner != owner { content = .loading }
                else if case .loading = content {}
                else { content = .loading }
                if !reportedLoading { reportedLoading = true; loadStateChange?(.loading) }
            case .ready:
                content = value; loadStateChange?(.ready)
            case .failed(let error):
                content = value; loadStateChange?(.failed(error)); failure?(error)
            }
        }
    }

    func deactivate(_ token: UUID) {
        guard isOwner(token) else { return }
        owner = nil; relay = nil; revision += 1
        let token = revision
        // A StateObject can survive a temporary disappearance. Release its
        // old Rive even then, without publishing a callback for a removed view.
        Task { @MainActor [weak self] in
            guard let self, self.owner == nil, self.revision == token else { return }
            self.contentOwner = nil
            self.content = .loading
        }
    }
}

@MainActor
final class RiveDelegateRelay: RiveRuntime.RiveUIViewDelegate {
    weak var presentation: RivePresentationState?
    let owner: UUID

    init(presentation: RivePresentationState, owner: UUID) {
        self.presentation = presentation; self.owner = owner
    }

    func view(_ view: RiveRuntime.RiveUIView, didReceiveError error: RiveUIViewError) {
        guard let p = presentation, p.isOwner(owner) else { return }
        p.diagnostic?(error); p.delegate?.view(view, didReceiveError: error)
    }
}

@MainActor
private struct RiveAssetMountView: View {
    let configuration: RiveAssetView
    let workerResolver: RiveWorkerResolver
    let paused: Bool
    let frameRate: RiveRuntime.FrameRate
    @StateObject private var presentation = RivePresentationState()

    var body: some View {
        // This state object belongs to the mount identity, not the outer View.
        // A/B/A therefore cannot display an earlier A while its new load waits.
        ZStack {
            switch presentation.visibleContent {
            case .loading:
                configuration.loadingPlaceholder()
            case .ready(let rive):
                nativeView(rive)
            case .failed:
                SwiftUI.Color.clear
            }
            RiveLifecycleBridge(configuration: configuration, workerResolver: workerResolver,
                                presentation: presentation, updateToken: UUID())
                .frame(width: 0, height: 0)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }

    private func nativeView(_ rive: Rive) -> some View {
        let view = RiveRuntime.RiveUIViewRepresentable(rive: rive, delegate: presentation.relay)
            .frameRate(frameRate).paused(paused)
            .keyboardFocused(configuration.keyboardRequested, onResult: configuration.keyboardResult)
        #if canImport(UIKit)
        return view.semantics(configuration.nativeSemantics)
        #else
        return view
        #endif
    }
}

@MainActor
private struct RiveLifecycleBridge {
    let configuration: RiveAssetView
    let workerResolver: RiveWorkerResolver
    let presentation: RivePresentationState
    let updateToken: UUID

    @MainActor final class Coordinator {
        let session = RiveWorkerSession()
        let owner = UUID()

        func activate(_ bridge: RiveLifecycleBridge) {
            let p = bridge.presentation
            p.claim(owner)
            update(bridge)
            p.publish(.loading, owner: owner)
        }

        func update(_ bridge: RiveLifecycleBridge) {
            let p = bridge.presentation
            guard p.isOwner(owner) else { return }
            let c = bridge.configuration
            p.delegate = c.delegate
            p.failure = c.failure ?? c.onError
            p.diagnostic = c.diagnostic ?? c.onError
            p.loadStateChange = c.loadStateChange
            let owner = self.owner
            session.update(c.plan, worker: c.worker, resolver: bridge.workerResolver,
                fit: c.nativeFit, backgroundColor: c.nativeBackground,
                onRive: { [weak p] rive in
                    p?.publish(rive.map(RivePresentationState.Content.ready) ?? .loading, owner: owner)
                },
                onFailure: { [weak p] error in p?.publish(.failed(error), owner: owner) },
                onDiagnostic: { [weak p] error in
                    guard let p, p.isOwner(owner) else { return }
                    p.diagnostic?(error)
                })
        }

        func dismantle(_ presentation: RivePresentationState?) {
            presentation?.deactivate(owner)
            session.cancel()
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator() }
}

#if canImport(UIKit)
import UIKit
extension RiveLifecycleBridge: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let view = RiveLifecycleUIView()
        view.presentation = presentation
        context.coordinator.activate(self)
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { context.coordinator.update(self) }
    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) {
        coordinator.dismantle((view as? RiveLifecycleUIView)?.presentation)
    }
}
private final class RiveLifecycleUIView: UIView {
    weak var presentation: RivePresentationState?
}
#elseif canImport(AppKit)
import AppKit
extension RiveLifecycleBridge: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = RiveLifecycleNSView()
        view.presentation = presentation
        context.coordinator.activate(self)
        return view
    }
    func updateNSView(_ view: NSView, context: Context) { context.coordinator.update(self) }
    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        coordinator.dismantle((view as? RiveLifecycleNSView)?.presentation)
    }
}
private final class RiveLifecycleNSView: NSView {
    weak var presentation: RivePresentationState?
}
#endif
#endif
