/// UIKit facade emitted beside the common binding session, only where UIKit is available.
enum SwiftUIKitEmitter {
    static let source = #"""
#if canImport(UIKit) && canImport(RiveRuntime)
import UIKit
import RiveRuntime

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
    private var renderer: RiveUIView?
    private let session = RiveAssetSession()
    private var plan: RiveBindingPlan
    private var worker: Worker

    public var onError: (@MainActor (Error) -> Void)?

    public var isPaused = RiveUIView.Constants.Defaults.isPaused {
        didSet { renderer?.isPaused = isPaused }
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
        worker: Worker,
        fit: Fit = .contain(alignment: .center),
        backgroundColor: RiveRuntime.Color = .init(red: 0, green: 0, blue: 0, alpha: 0),
        onError: (@MainActor (Error) -> Void)? = nil
    ) {
        self.init(plan: RiveBindingPlan(selection: selection.selection), worker: worker,
                  fit: fit, backgroundColor: backgroundColor, onError: onError)
    }

    public convenience init<Properties>(
        _ configuration: RiveBindingConfiguration<Properties>,
        worker: Worker,
        fit: Fit = .contain(alignment: .center),
        backgroundColor: RiveRuntime.Color = .init(red: 0, green: 0, blue: 0, alpha: 0),
        onError: (@MainActor (Error) -> Void)? = nil
    ) {
        self.init(plan: configuration.plan, worker: worker, fit: fit,
                  backgroundColor: backgroundColor, onError: onError)
    }

    private init(
        plan: RiveBindingPlan,
        worker: Worker,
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
    }

    @available(*, unavailable)
    public required init?(coder: NSCoder) {
        fatalError("RiveAssetUIView must be initialized with a generated selection or configuration.")
    }

    /// Replaces the selection, retaining the view's presentation settings.
    public func configure<S: RiveAssetSelection>(_ selection: S, worker: Worker) {
        plan = RiveBindingPlan(selection: selection.selection)
        self.worker = worker
        refresh()
    }

    /// Updates a typed configuration. A changed source remounts; an updated
    /// binding destination for the same source is refreshed without remounting.
    public func configure<Properties>(_ configuration: RiveBindingConfiguration<Properties>, worker: Worker) {
        plan = configuration.plan
        self.worker = worker
        refresh()
    }

    public override func didMoveToWindow() {
        super.didMoveToWindow()
        if window == nil {
            session.cancel()
            replaceRenderer(with: nil)
        } else {
            refresh()
        }
    }

    private func refresh() {
        guard window != nil else { return }
        session.update(
            plan, worker: worker, fit: fit, backgroundColor: riveBackgroundColor,
            onRive: { [weak self] rive in
                guard let self, self.window != nil else { return }
                self.replaceRenderer(with: rive)
            },
            onError: { [weak self] error in
                guard let self, self.window != nil else { return }
                self.report(error)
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

        let renderer = RiveUIView(rive: rive, delegate: self, isPaused: isPaused)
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
        report(error)
    }

    private func report(_ error: Error) {
        if let onError { onError(error) }
        else { NSLog("Rive asset: %@", error.localizedDescription) }
    }
}
#endif
"""#
}
