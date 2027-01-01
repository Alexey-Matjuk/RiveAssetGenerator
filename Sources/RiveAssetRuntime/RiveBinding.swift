import Foundation
import Observation
import OSLog
@_exported import RiveAssetCore
@_exported import RiveRuntime

public typealias RiveColor = RiveRuntime.Color

private let bindingLogger = Logger(subsystem: "io.github.alexeymatjuk.riveassets", category: "Binding")

/// Only selections with an unambiguous authored primary model support the
/// typed binding API. A different explicit model remains native SDK territory.
public protocol RiveAssetBindableSelection: RiveAssetSelection {
    associatedtype Models
    var viewModels: Models { get }
}

public extension RiveAssetBindableSelection {
    func viewModel<P, I>(
        _ model: KeyPath<Models, RiveModel<P, I>>,
        instance: KeyPath<I, RivePreset>? = nil
    ) -> RiveBindingConfiguration<P> {
        let definition = viewModels[keyPath: model]
        let preset = instance.map { definition.instances[keyPath: $0].name }
        return .init(
            properties: definition.properties,
            plan: .init(selection: selection, model: definition.name,
                        preset: preset.map(RivePresetChoice.named) ?? (definition.hasDefault ? .authoredDefault : .blank))
        )
    }
}

public struct RivePreset {
    let name: String
    public init(name: String) { self.name = name }
}

public struct RiveModel<Properties, Instances> {
    let name: String
    let properties: Properties
    let instances: Instances
    let hasDefault: Bool
    public init(name: String, properties: Properties, instances: Instances, hasDefault: Bool) {
        self.name = name; self.properties = properties; self.instances = instances; self.hasDefault = hasDefault
    }
}

public enum RiveInitialValueSource: Hashable {
    case binding
    case rive
}

enum RivePresetChoice: Hashable {
    case named(String)
    case authoredDefault
    case blank
}

public struct RivePropertyKey<Value: Equatable & Sendable> {
    public let path: String
    let read: @MainActor (RiveRuntime.ViewModelInstance) async throws -> Value
    let write: @MainActor (RiveRuntime.ViewModelInstance, Value) -> Void
    let stream: @MainActor (RiveRuntime.ViewModelInstance) -> AsyncThrowingStream<Value, Error>
}

extension RivePropertyKey where Value == Float {
    public static func number(_ path: String) -> Self {
        let property = RiveRuntime.NumberProperty(path: path)
        return .init(path: path, read: { try await $0.value(of: property) },
                     write: { $0.setValue(of: property, to: $1) }, stream: { $0.valueStream(of: property) })
    }
}

extension RivePropertyKey where Value == String {
    public static func string(_ path: String) -> Self {
        let property = RiveRuntime.StringProperty(path: path)
        return .init(path: path, read: { try await $0.value(of: property) },
                     write: { $0.setValue(of: property, to: $1) }, stream: { $0.valueStream(of: property) })
    }
}

extension RivePropertyKey where Value == Bool {
    public static func boolean(_ path: String) -> Self {
        let property = RiveRuntime.BoolProperty(path: path)
        return .init(path: path, read: { try await $0.value(of: property) },
                     write: { $0.setValue(of: property, to: $1) }, stream: { $0.valueStream(of: property) })
    }
}

extension RivePropertyKey where Value == RiveRuntime.Color {
    public static func color(_ path: String) -> Self {
        let property = RiveRuntime.ColorProperty(path: path)
        return .init(path: path, read: { try await $0.value(of: property) },
                     write: { $0.setValue(of: property, to: $1) }, stream: { $0.valueStream(of: property) })
    }
}

extension RivePropertyKey where Value: RawRepresentable, Value.RawValue == String {
    public static func enumeration(_ path: String) -> Self {
        let property = RiveRuntime.EnumProperty(path: path)
        return .init(path: path, read: { instance in
            let raw = try await instance.value(of: property)
            guard let value = Value(rawValue: raw) else { throw RiveAssetBindingError.unknownEnumValue(path, raw) }
            return value
        }, write: { $0.setValue(of: property, to: $1.rawValue) }, stream: { instance in
            let values = instance.valueStream(of: property)
            return AsyncThrowingStream { continuation in
                let task = Task { @MainActor in
                    do {
                        for try await raw in values {
                            guard let value = Value(rawValue: raw) else {
                                throw RiveAssetBindingError.unknownEnumValue(path, raw)
                            }
                            continuation.yield(value)
                        }
                        continuation.finish()
                    } catch { continuation.finish(throwing: error) }
                }
                continuation.onTermination = { _ in task.cancel() }
            }
        })
    }
}

/// A one-shot ViewModel Trigger event, not a persistent bindable value.
public struct RiveTriggerKey: Sendable {
    public let path: String

    public static func trigger(_ path: String) -> Self { .init(path: path) }

    @MainActor
    func stream(_ instance: RiveRuntime.ViewModelInstance) -> AsyncThrowingStream<Void, Error> {
        instance.stream(of: RiveRuntime.TriggerProperty(path: path))
    }
}

@MainActor
struct RiveTriggerDescriptor {
    let key: RiveTriggerKey
    let callback: @MainActor () -> Void
}

/// Owns one stream per property path. Replacing a callback does not replace
/// the stream; removing a path cancels just that subscription.
@MainActor
final class RiveTriggerSubscriptions {
    private var channels: [String: RiveTriggerChannel] = [:]

    func update(_ descriptors: [RiveTriggerDescriptor],
                stream: @MainActor (RiveTriggerKey) -> AsyncThrowingStream<Void, Error>,
                isCurrent: @escaping @MainActor () -> Bool,
                onDiagnostic: @escaping @MainActor (Error) -> Void) {
        let paths = Set(descriptors.map { $0.key.path })
        for path in Array(channels.keys) where !paths.contains(path) {
            channels.removeValue(forKey: path)?.stop()
        }
        for descriptor in descriptors {
            let path = descriptor.key.path
            let callback: @MainActor () -> Void = {
                guard isCurrent() else { return }
                descriptor.callback()
            }
            if let existing = channels[path] {
                existing.replaceCallback(callback)
            } else {
                // Creating the native stream enqueues its subscription now,
                // before asynchronous state machine creation/rendering.
                let events = stream(descriptor.key)
                channels[path] = RiveTriggerChannel(events: events, callback: callback,
                    onDiagnostic: { error in
                        guard isCurrent() else { return }
                        onDiagnostic(error)
                    })
            }
        }
    }

    func stop() {
        channels.values.forEach { $0.stop() }
        channels.removeAll()
    }
}

@MainActor
final class RiveTriggerChannel {
    private var callback: @MainActor () -> Void
    private var active = true
    private var task: Task<Void, Never>?

    init(events: AsyncThrowingStream<Void, Error>, callback: @escaping @MainActor () -> Void,
         onDiagnostic: @escaping @MainActor (Error) -> Void) {
        self.callback = callback
        task = Task { @MainActor [weak self] in
            do {
                for try await _ in events {
                    guard let self, self.active, !Task.isCancelled else { return }
                    // A trigger has no value to compare or seed. Every native
                    // emission independently invokes the current callback.
                    self.callback()
                }
            } catch is CancellationError {} catch {
                guard let self, self.active, !Task.isCancelled else { return }
                onDiagnostic(error)
            }
        }
    }

    func replaceCallback(_ callback: @escaping @MainActor () -> Void) {
        self.callback = callback
    }

    func stop() {
        active = false
        task?.cancel(); task = nil
    }

    deinit { task?.cancel() }
}

enum RiveAssetBindingError: LocalizedError {
    case unknownEnumValue(String, String)
    var errorDescription: String? {
        switch self {
        case .unknownEnumValue(let path, let value): "Unknown Rive enum value \(value) at \(path)."
        }
    }
}

struct RiveObservationIdentity: Hashable {
    let object: ObjectIdentifier
    let property: AnyKeyPath
}

@MainActor
struct RiveBindingDestination<Value: Equatable & Sendable> {
    let get: @MainActor () -> Value
    let set: @MainActor (Value) -> Void
    // Observation callbacks are one-shot. The channel re-arms after each callback.
    let observe: (@MainActor (@escaping @Sendable () -> Void) -> Void)?
    var observationIdentity: RiveObservationIdentity? = nil
}

struct RiveBindingIdentity: Hashable {
    let path: String
    let type: ObjectIdentifier
    let initial: RiveInitialValueSource
}

@MainActor
struct RiveAnyBinding {
    let identity: RiveBindingIdentity
    let destination: Any
    let track: @MainActor () -> Void
    let make: (RiveRuntime.ViewModelInstance, @escaping @MainActor (Error) -> Void) -> any RiveBindingChannel
}

struct RiveBindingPlan {
    let selection: RiveSelection
    var model: String? = nil
    var preset: RivePresetChoice? = nil
    var bindings: [RiveAnyBinding] = []
    var triggers: [RiveTriggerDescriptor] = []
}

public struct RiveBindingConfiguration<Properties> {
    let properties: Properties
    var plan: RiveBindingPlan
    public var size: CGSize { plan.selection.size }

    @MainActor
    func adding<Value>(_ key: KeyPath<Properties, RivePropertyKey<Value>>,
                       destination: RiveBindingDestination<Value>,
                       initialValue: RiveInitialValueSource) -> Self {
        let property = properties[keyPath: key]
        let identity = RiveBindingIdentity(path: property.path, type: ObjectIdentifier(Value.self), initial: initialValue)
        let binding = RiveAnyBinding(identity: identity, destination: destination, track: { _ = destination.get() }, make: { instance, onError in
            RiveValueChannel(port: .init(read: { try await property.read(instance) },
                write: { property.write(instance, $0) }, stream: { property.stream(instance) }), destination: destination,
                             initial: initialValue, onError: onError)
        })
        var copy = self
        if let index = copy.plan.bindings.firstIndex(where: { $0.identity.path == identity.path }) {
            bindingLogger.warning("Duplicate binding for \"\(identity.path, privacy: .public)\". Previous binding ignored; the last binding wins.")
            copy.plan.bindings[index] = binding
        } else {
            copy.plan.bindings.append(binding)
        }
        return copy
    }

    /// Observe a typed ViewModel Trigger. The callback runs on the main actor
    /// for each native emission; there is no initial synthetic value.
    /// Repeating a path uses the last declared callback.
    @MainActor
    public func onTrigger(_ key: KeyPath<Properties, RiveTriggerKey>,
                          _ callback: @escaping @MainActor () -> Void) -> Self {
        let property = properties[keyPath: key]
        var copy = self
        copy.plan.triggers.removeAll { $0.key.path == property.path }
        copy.plan.triggers.append(.init(key: property, callback: callback))
        return copy
    }

    @available(iOS 17, macOS 14, tvOS 17, visionOS 1, macCatalyst 17, *)
    @MainActor
    public func bind<Value, Model: AnyObject & Observation.Observable>(
        _ key: KeyPath<Properties, RivePropertyKey<Value>>, to model: Model,
        at path: ReferenceWritableKeyPath<Model, Value>,
        initialValue: RiveInitialValueSource = .binding
    ) -> Self {
        adding(key, destination: .init(get: { model[keyPath: path] },
            set: { model[keyPath: path] = $0 },
            observe: { callback in
                withObservationTracking { _ = model[keyPath: path] } onChange: { callback() }
            }, observationIdentity: .init(object: ObjectIdentifier(model), property: path)), initialValue: initialValue)
    }

    @available(iOS 17, macOS 14, tvOS 17, visionOS 1, macCatalyst 17, *)
    @MainActor
    public func bind<Model: AnyObject & Observation.Observable>(
        _ key: KeyPath<Properties, RivePropertyKey<Float>>, to model: Model,
        at path: ReferenceWritableKeyPath<Model, Double>,
        initialValue: RiveInitialValueSource = .binding
    ) -> Self {
        adding(key, destination: .init(get: { Float(model[keyPath: path]) },
            set: { model[keyPath: path] = Double($0) },
            observe: { callback in
                withObservationTracking { _ = model[keyPath: path] } onChange: { callback() }
            }, observationIdentity: .init(object: ObjectIdentifier(model), property: path)), initialValue: initialValue)
    }
}

@MainActor
protocol RiveBindingChannel: AnyObject {
    func replaceDestination(_ binding: RiveAnyBinding)
    func initialize() async throws
    func synchronize()
    func flush() async throws
    func publishInitial()
    func observe()
    func stop()
}

@MainActor
struct RiveValuePort<Value: Equatable & Sendable> {
    let read: @MainActor () async throws -> Value
    let write: @MainActor (Value) -> Void
    let stream: @MainActor () -> AsyncThrowingStream<Value, Error>
}

/// A single writer owns each typed path. Stream emissions are wakeups, not the
/// value to apply: a readback after the latest queued write avoids stale echoes.
@MainActor
final class RiveValueChannel<Value: Equatable & Sendable>: RiveBindingChannel {
    let port: RiveValuePort<Value>
    var destination: RiveBindingDestination<Value>
    let initial: RiveInitialValueSource
    let onError: @MainActor (Error) -> Void
    private var lastExternal: Value?
    private var pendingSeed: Value?
    private var revision = 0
    private var observationRevision = 0
    private var active = true
    private var ready = false
    private var listener: Task<Void, Never>?

    init(port: RiveValuePort<Value>, destination: RiveBindingDestination<Value>,
         initial: RiveInitialValueSource, onError: @escaping @MainActor (Error) -> Void) {
        self.port = port; self.destination = destination
        self.initial = initial; self.onError = onError
    }

    private func equal(_ lhs: Value?, _ rhs: Value) -> Bool {
        // NaN compares unequal to itself; do not loop indefinitely on such a number.
        if let l = lhs as? Float, let r = rhs as? Float, l.isNaN && r.isNaN { return true }
        return lhs == rhs
    }

    func replaceDestination(_ binding: RiveAnyBinding) {
        guard active, let target = binding.destination as? RiveBindingDestination<Value> else { return }
        let previous = destination.observationIdentity
        destination = target
        if ready {
            if previous != target.observationIdentity || (target.observe != nil && target.observationIdentity == nil) {
                armObservation()
            }
            synchronize()
        }
    }

    func initialize() async throws {
        if initial == .binding {
            let value = destination.get()
            lastExternal = value
            port.write(value)
            _ = try await port.read()
        } else {
            let native = try await port.read()
            guard active, !Task.isCancelled else { throw CancellationError() }
            // Keep authored values pending until the entire animation has
            // prepared successfully, not just this individual property.
            pendingSeed = native
            return
        }
        guard active, !Task.isCancelled else { throw CancellationError() }
        ready = true
        synchronize() // update any value changed while loading
    }

    func synchronize() {
        guard active, ready else { return }
        let value = destination.get()
        guard !equal(lastExternal, value) else { return }
        lastExternal = value
        revision += 1
        port.write(value)
    }

    func flush() async throws {
        guard active, !Task.isCancelled else { throw CancellationError() }
        if !ready { return } // authored initial value is waiting for publication
        synchronize()
        _ = try await port.read()
        guard active, !Task.isCancelled else { throw CancellationError() }
        synchronize()
    }

    func publishInitial() {
        guard active, let native = pendingSeed else { return }
        pendingSeed = nil
        ready = true
        lastExternal = native
        if !equal(destination.get(), native) { destination.set(native) }
    }

    func observe() {
        guard active, ready, listener == nil else { return }
        armObservation()
        // Register synchronously before yielding so the first native change is observed.
        let values = port.stream()
        listener = Task { @MainActor [weak self] in
            do {
                for try await _ in values {
                    guard let self, self.active, !Task.isCancelled else { return }
                    try await self.refreshFromNative()
                }
            } catch is CancellationError {} catch {
                guard let self, self.active, !Task.isCancelled else { return }
                self.onError(error)
            }
        }
    }

    private func armObservation() {
        observationRevision += 1
        let token = observationRevision
        destination.observe? { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.active, self.observationRevision == token else { return }
                self.synchronize()
                self.armObservation()
            }
        }
    }

    private func refreshFromNative() async throws {
        // Detect external edits even if a SwiftUI/Observation callback is queued.
        let previousRevision = revision
        synchronize()
        guard previousRevision == revision else { return }
        let token = revision
        let native = try await port.read()
        guard active, !Task.isCancelled, token == revision else { return }
        synchronize()
        guard token == revision else { return }
        lastExternal = native
        if !equal(destination.get(), native) { destination.set(native) }
    }

    func stop() {
        active = false
        pendingSeed = nil
        observationRevision += 1
        listener?.cancel()
        listener = nil
    }

    deinit { listener?.cancel() }
}

struct RiveAssetMountID: Hashable {
    let asset: RiveSelection.Identity
    let board: String?
    let machine: String?
    let model: String?
    let preset: RivePresetChoice?
    let bindings: [RiveBindingIdentity]
}

extension RiveBindingPlan {
    @MainActor
    func mountID() -> RiveAssetMountID {
        .init(asset: selection.identity,
              board: selection.artboard, machine: selection.machine,
              model: model, preset: preset, bindings: bindings.map(\.identity))
    }
}

/// Identity equality is insufficient for A -> B -> A. Each new mount gets a
/// distinct token and cancellation invalidates all previously issued tokens.
struct RiveMountGate {
    private(set) var identity: RiveAssetMountID?
    private(set) var generation = 0
    mutating func begin(_ value: RiveAssetMountID) -> Int {
        generation += 1
        identity = value
        return generation
    }
    mutating func invalidate() {
        generation += 1
        identity = nil
    }
    func contains(_ token: Int) -> Bool { identity != nil && generation == token }
}

@MainActor
final class RiveAssetSession {
    private var gate = RiveMountGate()
    private var plan: RiveBindingPlan?
    private var channels: [any RiveBindingChannel] = []
    private let triggerSubscriptions = RiveTriggerSubscriptions()
    private var loading: Task<Void, Never>?
    private var rive: RiveRuntime.Rive?
    // Retain the exact instance the state machine is rendering.
    private var instance: RiveRuntime.ViewModelInstance?
    private var fit: RiveRuntime.Fit = .contain(alignment: .center)
    private var backgroundColor: RiveRuntime.Color = .init(red: 0, green: 0, blue: 0, alpha: 0)
    private var onRive: (@MainActor (RiveRuntime.Rive?) -> Void)?
    private var onFailure: (@MainActor (Error) -> Void)?
    private var onDiagnostic: (@MainActor (Error) -> Void)?

    func update(_ plan: RiveBindingPlan, worker: RiveRuntime.Worker,
                fit: RiveRuntime.Fit, backgroundColor: RiveRuntime.Color,
                onRive: @escaping @MainActor (RiveRuntime.Rive?) -> Void,
                onFailure: @escaping @MainActor (Error) -> Void,
                onDiagnostic: @escaping @MainActor (Error) -> Void) {
        let identity = plan.mountID()
        self.fit = fit; self.backgroundColor = backgroundColor
        self.onRive = onRive; self.onFailure = onFailure; self.onDiagnostic = onDiagnostic
        if identity == gate.identity {
            self.plan = plan
            for (channel, descriptor) in zip(channels, plan.bindings) { channel.replaceDestination(descriptor) }
            if let instance { refreshTriggers(plan.triggers, instance: instance, token: gate.generation) }
            if let rive { rive.fit = fit; rive.backgroundColor = backgroundColor }
            return
        }
        invalidate()
        self.plan = plan
        let token = gate.begin(identity)
        onRive(nil)
        loading = Task { @MainActor [weak self] in
            do {
                let file = try await RiveRuntime.File(source: plan.selection.source(), worker: worker)
                guard self?.isCurrent(token) == true else { return }
                let artboard = try await file.createArtboard(plan.selection.artboard)
                guard self?.isCurrent(token) == true else { return }
                let vm: RiveRuntime.ViewModelInstance?
                if let model = plan.model, let preset = plan.preset {
                    let source: RiveRuntime.ViewModelInstanceSource
                    switch preset {
                    case .named(let name): source = .name(name, from: .name(model))
                    case .authoredDefault: source = .viewModelDefault(from: .name(model))
                    case .blank: source = .blank(from: .name(model))
                    }
                    vm = try await file.createViewModelInstance(source)
                } else { vm = nil }
                guard self?.isCurrent(token) == true else { return }
                if let vm {
                    self?.instance = vm
                    self?.refreshTriggers(self?.plan?.triggers ?? [], instance: vm, token: token)
                    let pending = self?.plan?.bindings ?? []
                    let channels = pending.map { binding in
                        binding.make(vm) { [weak self] error in
                            guard self?.isCurrent(token) == true else { return }
                            self?.onDiagnostic?(error)
                        }
                    }
                    self?.channels = channels
                    for channel in channels {
                        try await channel.initialize()
                        guard self?.isCurrent(token) == true else { return }
                    }
                }
                let machine: RiveRuntime.StateMachine
                if let vm {
                    machine = try await artboard.createStateMachine(plan.selection.machine, binding: vm)
                } else {
                    machine = try await artboard.createStateMachine(plan.selection.machine)
                }
                guard self?.isCurrent(token) == true else { return }
                let prepared = try await RiveRuntime.Rive(file: file, artboard: artboard, stateMachine: machine,
                    fit: fit, backgroundColor: backgroundColor)
                guard self?.isCurrent(token) == true else { return }
                let channels = self?.channels ?? []
                for channel in channels {
                    try await channel.flush()
                    guard self?.isCurrent(token) == true else { return }
                }
                guard let self, self.isCurrent(token) else { return }
                for channel in channels {
                    channel.publishInitial()
                    guard self.isCurrent(token) else { return }
                }
                // A preset callback can change another binding; re-read every
                // external value again after all pending seeds are published.
                for channel in channels {
                    channel.synchronize()
                    channel.observe()
                    guard self.isCurrent(token) else { return }
                }
                prepared.fit = self.fit; prepared.backgroundColor = self.backgroundColor
                self.instance = vm; self.rive = prepared
                // Initial writes have been submitted before the native view can draw.
                self.onRive?(prepared)
            } catch {
                // Invalidation cancels the task and already stops all channels.
                // A native cancellation error on a still-current mount is a load failure.
                guard let self, self.isCurrent(token) else { return }
                self.channels.forEach { $0.stop() }; self.channels.removeAll()
                self.triggerSubscriptions.stop()
                self.instance = nil
                self.onFailure?(error)
            }
        }
    }

    private func refreshTriggers(_ descriptors: [RiveTriggerDescriptor], instance: RiveRuntime.ViewModelInstance,
                                 token: Int) {
        triggerSubscriptions.update(descriptors, stream: { $0.stream(instance) },
            isCurrent: { [weak self] in self?.isCurrent(token) == true },
            onDiagnostic: { [weak self] error in self?.onDiagnostic?(error) })
    }

    private func isCurrent(_ token: Int) -> Bool { gate.contains(token) && !Task.isCancelled }

    private func invalidate() {
        gate.invalidate()
        loading?.cancel(); loading = nil
        channels.forEach { $0.stop() }; channels.removeAll()
        triggerSubscriptions.stop()
        instance = nil; rive = nil; plan = nil
    }

    func cancel() {
        invalidate()
        onRive?(nil)
        onRive = nil; onFailure = nil; onDiagnostic = nil
    }

    deinit { loading?.cancel() }
}
