import Foundation
import RiveAssetCore
import RiveRuntime

#if canImport(UIKit) && canImport(RiveRuntime)
import UIKit
import OSLog

/// Displays a generated Rive selection using the native UIKit Rive renderer.
///
/// Owns its binding session. It starts when attached to a window, and cancels
/// that session when detached. Changing a selection starts a new mount;
/// updating bound values does not restart playback.
/// For continuous UIKit model updates, use the Observation model/key-path
/// binding on platforms supporting Swift Observation. For a SwiftUI Binding
/// without an observation source,
/// call configure again to refresh the current value.
@MainActor
public final class RiveAssetUIView: UIView, RiveUIViewDelegate {
    private static let logger = Logger(subsystem: "TypeRive", category: "Runtime")
    private var renderer: RiveUIView?
    private let session = RiveWorkerSession()
    private let workerResolver = RiveWorkerResolver()
    private var plan: RiveBindingPlan
    private let worker: RiveWorkerSource

    /// Legacy combined fallback for callbacks not handled separately.
    public var onError: (@MainActor (Error) -> Void)?
    public var onFailure: (@MainActor (Error) -> Void)?
    public var onDiagnostic: (@MainActor (Error) -> Void)?
    public var onLoadStateChange: (@MainActor (RiveAssetLoadState) -> Void)?
    public private(set) var loadState: RiveAssetLoadState = .loading

    /// A native view displayed only while asynchronous preparation is pending.
    public var placeholderView: UIView? {
        didSet {
            oldValue?.removeFromSuperview()
            guard let placeholderView else { return }
            placeholderView.translatesAutoresizingMaskIntoConstraints = false
            addSubview(placeholderView)
            NSLayoutConstraint.activate([
                placeholderView.leadingAnchor.constraint(equalTo: leadingAnchor),
                placeholderView.trailingAnchor.constraint(equalTo: trailingAnchor),
                placeholderView.topAnchor.constraint(equalTo: topAnchor),
                placeholderView.bottomAnchor.constraint(equalTo: bottomAnchor),
            ])
            updatePlaceholder()
        }
    }

    public var size: CGSize { plan.selection.size }
    public override var intrinsicContentSize: CGSize { size }

    /// Opt in to pausing while the system Reduce Motion preference is enabled.
    public var respectReducedMotion = false {
        didSet { updateEffectivePause() }
    }

    public var isPaused = RiveUIView.Constants.Defaults.isPaused {
        didSet { updateEffectivePause() }
    }

    public var frameRate = RiveUIView.Constants.Defaults.frameRate {
        didSet { renderer?.frameRate = frameRate }
    }

    public var semantics = RiveUIView.Constants.Defaults.semantics {
        didSet { renderer?.semantics = semantics }
    }

    public var fit: Fit {
        didSet { refresh() }
    }

    /// The color behind the Rive artboard, distinct from UIView.backgroundColor.
    public var riveBackgroundColor: RiveRuntime.Color {
        didSet { refresh() }
    }

    public convenience init<S: RiveAssetSelection>(
        _ selection: S,
        worker: RiveWorkerSource = .shared,
        fit: Fit = .contain(alignment: .center),
        backgroundColor: RiveRuntime.Color = .init(red: 0, green: 0, blue: 0, alpha: 0),
        onError: (@MainActor (Error) -> Void)? = nil
    ) {
        self.init(plan: RiveBindingPlan(selection: selection.selection), worker: worker,
                  fit: fit, backgroundColor: backgroundColor, onError: onError)
    }

    public convenience init<Properties>(
        _ configuration: RiveBindingConfiguration<Properties>,
        worker: RiveWorkerSource = .shared,
        fit: Fit = .contain(alignment: .center),
        backgroundColor: RiveRuntime.Color = .init(red: 0, green: 0, blue: 0, alpha: 0),
        onError: (@MainActor (Error) -> Void)? = nil
    ) {
        self.init(plan: configuration.plan, worker: worker, fit: fit,
                  backgroundColor: backgroundColor, onError: onError)
    }

    private init(
        plan: RiveBindingPlan,
        worker: RiveWorkerSource = .shared,
        fit: Fit,
        backgroundColor: RiveRuntime.Color,
        onError: (@MainActor (Error) -> Void)?
    ) {
        self.plan = plan
        self.worker = worker
        self.fit = fit
        self.riveBackgroundColor = backgroundColor
        self.onError = onError
        super.init(frame: .zero)
        NotificationCenter.default.addObserver(self, selector: #selector(reducedMotionChanged(_:)),
            name: UIAccessibility.reduceMotionStatusDidChangeNotification, object: nil)
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        Self.logger.error("RiveAssetUIView requires a generated selection or configuration.")
        return nil
    }

    /// Replaces the selection, retaining the view's presentation settings.
    public func configure<S: RiveAssetSelection>(_ selection: S) {
        replacePlan(.init(selection: selection.selection))
    }

    /// Updates a typed configuration. A changed source remounts; an updated
    /// binding destination for the same source is refreshed without remounting.
    public func configure<Properties>(_ configuration: RiveBindingConfiguration<Properties>) {
        replacePlan(configuration.plan)
    }

    private func replacePlan(_ newPlan: RiveBindingPlan) {
        let oldSize = size
        let changedMount = plan.mountID() != newPlan.mountID()
        plan = newPlan
        if oldSize != size { invalidateIntrinsicContentSize() }
        if changedMount { setState(.loading); replaceRenderer(with: nil) }
        refresh()
    }

    @discardableResult
    public func becomeKeyboardResponder() -> Bool {
        renderer?.becomeKeyboardResponder() ?? false
    }

    @discardableResult
    public func resignKeyboardResponder() -> Bool {
        renderer?.resignKeyboardResponder() ?? false
    }

    private var effectivePaused: Bool { isPaused || (respectReducedMotion && UIAccessibility.isReduceMotionEnabled) }

    @objc private func reducedMotionChanged(_ notification: Notification) { updateEffectivePause() }

    private func updateEffectivePause() { renderer?.isPaused = effectivePaused }

    private func updatePlaceholder() {
        if case .loading = loadState { placeholderView?.isHidden = false }
        else { placeholderView?.isHidden = true }
    }

    private func setState(_ state: RiveAssetLoadState) {
        if case .loading = loadState, case .loading = state {
            updatePlaceholder()
            return
        }
        loadState = state
        updatePlaceholder()
        onLoadStateChange?(state)
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            session.cancel()
            replaceRenderer(with: nil)
            setState(.loading)
        } else {
            if case .loading = loadState { onLoadStateChange?(.loading) }
            refresh()
        }
    }

    private func refresh() {
        guard window != nil else { return }
        session.update(
            plan, worker: worker, resolver: workerResolver, fit: fit, backgroundColor: riveBackgroundColor,
            onRive: { [weak self] rive in
                guard let self, self.window != nil else { return }
                self.replaceRenderer(with: rive)
                self.setState(rive == nil ? .loading : .ready)
            },
            onFailure: { [weak self] error in
                guard let self, self.window != nil else { return }
                self.setState(.failed(error))
                self.reportFailure(error)
            },
            onDiagnostic: { [weak self] error in
                guard let self, self.window != nil else { return }
                self.reportDiagnostic(error)
            }
        )
    }

    private func replaceRenderer(with rive: Rive?) {
        // Reuse the native view for the same prepared content. A new source
        // gets a fresh native surface, so no pixels or late renderer errors
        // from the removed source can leak into the next mount.
        guard renderer?.rive !== rive else { return }
        if let renderer {
            renderer.delegate = nil
            renderer.rive = nil
            renderer.removeFromSuperview()
            self.renderer = nil
        }
        guard let rive else { return }

        let renderer = RiveUIView(rive: rive, delegate: self, isPaused: effectivePaused)
        renderer.frameRate = frameRate
        renderer.semantics = semantics
        renderer.translatesAutoresizingMaskIntoConstraints = false
        self.renderer = renderer
        addSubview(renderer)
        NSLayoutConstraint.activate([
            renderer.leadingAnchor.constraint(equalTo: leadingAnchor),
            renderer.trailingAnchor.constraint(equalTo: trailingAnchor),
            renderer.topAnchor.constraint(equalTo: topAnchor),
            renderer.bottomAnchor.constraint(equalTo: bottomAnchor),
        ])
    }

    public func view(_ view: RiveUIView, didReceiveError error: RiveUIViewError) {
        guard view === renderer, window != nil else { return }
        reportDiagnostic(error)
    }

    private func reportFailure(_ error: Error) {
        if let callback = onFailure ?? onError { callback(error) }
        else { Self.logger.error("Rive asset load: \(error.localizedDescription)") }
    }

    private func reportDiagnostic(_ error: Error) {
        if let callback = onDiagnostic ?? onError { callback(error) }
        else { Self.logger.error("Rive asset diagnostic: \(error.localizedDescription)") }
    }
}
#endif
