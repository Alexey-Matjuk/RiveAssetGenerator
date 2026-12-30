// Compiled with the shared runtime implementation with the real Rive Apple SDK.
import Foundation
import RiveAssetCore
import SwiftUI
import Observation
import RiveRuntime
#if canImport(AppKit)
import AppKit
#endif

@MainActor
private final class Storage {
    var value: Float
    var received: [Float] = []
    init(_ value: Float) { self.value = value }
    var destination: RiveBindingDestination<Float> {
        .init(get: { self.value }, set: { self.received.append($0); self.value = $0 }, observe: nil)
    }
}

@Observable
private final class ObservableStorage {
    var value: Float = 0.5
}

@MainActor
private final class Port {
    var value: Float = 0
    var writes: [Float] = []
    var readCount = 0
    var holdRead = false
    var pendingRead: CheckedContinuation<Float, Never>?
    let stream: AsyncThrowingStream<Float, Error>
    let continuation: AsyncThrowingStream<Float, Error>.Continuation

    init() {
        (stream, continuation) = AsyncThrowingStream.makeStream(of: Float.self)
    }

    var port: RiveValuePort<Float> {
        .init(read: {
            self.readCount += 1
            if self.holdRead {
                self.holdRead = false
                return await withCheckedContinuation { self.pendingRead = $0 }
            }
            return self.value
        }, write: { value in self.value = value; self.writes.append(value) },
           stream: { self.stream })
    }

    func native(_ value: Float) {
        self.value = value
        continuation.yield(value)
    }
}

@MainActor
private func eventual(_ description: String, _ test: () -> Bool) async {
    for _ in 0..<500 {
        if test() { return }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    fatalError(description)
}

@MainActor
private final class TriggerHarness {
    var openings: [String: Int] = [:]
    var terminations: [String: Int] = [:]
    var events: [String: AsyncThrowingStream<Void, Error>.Continuation] = [:]

    func stream(_ key: RiveTriggerKey) -> AsyncThrowingStream<Void, Error> {
        openings[key.path, default: 0] += 1
        let (stream, continuation) = AsyncThrowingStream<Void, Error>.makeStream(of: Void.self)
        events[key.path] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { @MainActor in self?.terminations[key.path, default: 0] += 1 }
        }
        return stream
    }

    func emit(_ path: String) { events[path]?.yield(()) }
    func fail(_ path: String, _ error: Error) { events[path]?.finish(throwing: error) }
}

private struct TestTriggerProperties {
    var first: RiveTriggerKey { .trigger("First") }
    var nested: RiveTriggerKey { .trigger("Nested/Click") }
}

private struct LayoutFixture: RiveAssetFileSelection {
    var selection: RiveSelection {
        .init(resourceName: "layout_fixture",
            metadata: .init(artboards: [.init(name: "Panel", size: CGSize(width: 320, height: 540),
                timelines: [], viewModelIndex: nil, machines: [])], viewModels: [], enums: []),
            resourceNames: ["layout_fixture"], bundle: Bundle.main)
    }
}

@main
enum BindingChannelTest {
    @MainActor
    static func main() async throws {
        // Two independent waiters share one lazy async initialization; canceling
        // one waiter does not cancel that initialization.
        let shared = RiveAsyncValue<Int>()
        var starts = 0
        var pending: CheckedContinuation<Int, Never>?
        let one = Task { @MainActor in
            try await shared.resolve {
                starts += 1
                return await withCheckedContinuation { pending = $0 }
            }
        }
        await eventual("shared initialization did not start") { pending != nil }
        let two = Task { @MainActor in
            try await shared.resolve { fatalError("duplicate worker factory") }
        }
        one.cancel()
        pending?.resume(returning: 7); pending = nil
        let sharedValue = try await two.value
        _ = try await one.value
        precondition(sharedValue == 7 && starts == 1 && shared.value == 7)
        let cached = try await shared.resolve { fatalError("worker recreated") }
        precondition(cached == 7)

        enum TestError: Error { case failed }
        let retry = RiveAsyncValue<Int>()
        do { _ = try await retry.resolve { throw TestError.failed }; fatalError("expected failure") }
        catch TestError.failed {}
        let recovered = try await retry.resolve { 9 }
        precondition(recovered == 9)

        // The view's original custom source is captured once. Retrying a
        // failed initialization must not substitute a closure from a later
        // SwiftUI value update, even if that update selects another asset.
        let resolver = RiveWorkerResolver()
        var attempts = 0
        resolver.capture(.custom { attempts += 1; throw TestError.failed })
        resolver.capture(.custom { fatalError("worker source replaced") })
        for _ in 0..<2 {
            do { _ = try await resolver.resolve(); fatalError("expected failure") }
            catch TestError.failed {}
        }
        precondition(attempts == 2 && resolver.ready == nil)
        print("Shared/custom worker lifecycle: PASS")

        precondition(!RivePlaybackPolicy.paused(local: nil, inherited: false,
            respectReducedMotion: nil, inheritedPolicy: false, accessibilityReduceMotion: true))
        precondition(RivePlaybackPolicy.paused(local: false, inherited: true,
            respectReducedMotion: true, inheritedPolicy: false, accessibilityReduceMotion: true))
        precondition(!RivePlaybackPolicy.paused(local: false, inherited: true,
            respectReducedMotion: false, inheritedPolicy: true, accessibilityReduceMotion: true))
        precondition(RivePlaybackPolicy.paused(local: nil, inherited: true,
            respectReducedMotion: false, inheritedPolicy: false, accessibilityReduceMotion: false))
        print("Rive playback policy: PASS")

        // Ownership is per native mount, including a retained SwiftUI state
        // object that is dismantled and later remounted.
        let presentation = RivePresentationState()
        let oldOwner = UUID(), newOwner = UUID()
        var failures = 0
        presentation.failure = { _ in failures += 1 }
        presentation.claim(oldOwner)
        presentation.publish(.failed(TestError.failed), owner: oldOwner)
        presentation.claim(newOwner)
        presentation.publish(.loading, owner: newOwner)
        presentation.deactivate(oldOwner)
        await Task.yield()
        precondition(failures == 0 && presentation.isOwner(newOwner))
        if case .loading = presentation.visibleContent {} else { fatalError("stale load state") }
        presentation.publish(.failed(TestError.failed), owner: newOwner)
        await eventual("current failure was not reported") { failures == 1 }
        presentation.deactivate(newOwner)
        if case .loading = presentation.visibleContent {} else { fatalError("dismantled state visible") }

        // A failure before a native Rive configuration exists belongs only to
        // the load callback. A view update must not spin on a failed factory.
        let failedResolver = RiveWorkerResolver()
        let failedSession = RiveWorkerSession()
        var loadAttempts = 0, loadFailures = 0, diagnostics = 0
        let failedPlan = RiveBindingPlan(selection: LayoutFixture().selection)
        func attemptLoad() {
            failedSession.update(failedPlan, worker: .custom {
                loadAttempts += 1
                throw TestError.failed
            }, resolver: failedResolver, fit: .contain(alignment: .center),
            backgroundColor: .init(red: 0, green: 0, blue: 0, alpha: 0),
            onRive: { _ in }, onFailure: { _ in loadFailures += 1 },
            onDiagnostic: { _ in diagnostics += 1 })
        }
        attemptLoad()
        await eventual("load failure did not arrive") { loadFailures == 1 }
        attemptLoad()
        try? await Task.sleep(nanoseconds: 40_000_000)
        precondition(loadAttempts == 1 && loadFailures == 1 && diagnostics == 0)
        failedSession.cancel()
        attemptLoad()
        await eventual("explicit remount did not retry the original worker source") { loadFailures == 2 }
        precondition(loadAttempts == 2 && diagnostics == 0)
        failedSession.cancel()
        print("Mount ownership / load failure distinction: PASS")

        #if canImport(AppKit)
        // The native SwiftUI layout engine, not just arithmetic, must honor
        // authored natural size and both unconstrained one-axis proposals.
        _ = NSApplication.shared
        let animation = RiveAssetView(LayoutFixture(), worker: .custom { throw TestError.failed })
            .onFailure { _ in }
        func layout<V: View>(_ view: V, expected: CGSize) {
            let host = NSHostingView(rootView: view)
            let size = host.fittingSize
            precondition(size.width.isFinite && size.height.isFinite)
            precondition(abs(size.width - expected.width) <= 1 && abs(size.height - expected.height) <= 1,
                         "Expected layout \(expected), got \(size)")
        }
        precondition(animation.size == CGSize(width: 320, height: 540))
        layout(animation, expected: .init(width: 320, height: 540))
        layout(animation.resizable().scaledToFit().frame(width: 160), expected: .init(width: 160, height: 270))
        layout(animation.resizable().scaledToFit().frame(height: 270), expected: .init(width: 160, height: 270))
        layout(animation.resizable().frame(width: 160, height: 100), expected: .init(width: 160, height: 100))
        layout(animation.resizable().scaledToFill().frame(width: 160, height: 100).clipped(),
               expected: .init(width: 160, height: 100))
        print("Actual SwiftUI authored/resizable layout: PASS")
        #endif

        // Typed trigger subscriptions are edge events, not values. The path
        // inventory and latest closures are independent of the native mount.
        let triggerBase = RiveBindingConfiguration(properties: TestTriggerProperties(),
            plan: RiveBindingPlan(selection: LayoutFixture().selection, model: "Controls", preset: .authoredDefault))
        var originalEvents = 0, replacementEvents = 0, nestedEvents = 0, triggerErrors = 0
        let firstTrigger = triggerBase.onTrigger(\.first) { originalEvents += 1 }
        let latestTrigger = firstTrigger.onTrigger(\.first) { replacementEvents += 1 }
        let nestedTrigger = latestTrigger.onTrigger(\.nested) { nestedEvents += 1 }
        precondition(latestTrigger.plan.triggers.count == 1 && nestedTrigger.plan.triggers.count == 2)
        precondition(triggerBase.plan.mountID() == nestedTrigger.plan.mountID())
        let triggerHarness = TriggerHarness()
        let triggerSubscriptions = RiveTriggerSubscriptions()
        var triggerCurrent = true
        func updateTriggers(_ configuration: RiveBindingConfiguration<TestTriggerProperties>) {
            triggerSubscriptions.update(configuration.plan.triggers, stream: triggerHarness.stream,
                isCurrent: { triggerCurrent }, onDiagnostic: { _ in triggerErrors += 1 })
        }
        updateTriggers(firstTrigger)
        await Task.yield()
        precondition(originalEvents == 0 && triggerHarness.openings["First"] == 1)
        triggerHarness.emit("First"); triggerHarness.emit("First")
        await eventual("two trigger emissions were not delivered") { originalEvents == 2 }
        updateTriggers(latestTrigger)
        updateTriggers(nestedTrigger)
        precondition(triggerHarness.openings == ["First": 1, "Nested/Click": 1])
        triggerHarness.emit("First"); triggerHarness.emit("Nested/Click")
        await eventual("latest or nested trigger callback missing") { replacementEvents == 1 && nestedEvents == 1 }
        precondition(originalEvents == 2)
        updateTriggers(latestTrigger)
        await eventual("removed path did not cancel its stream") { triggerHarness.terminations["Nested/Click"] == 1 }
        triggerHarness.emit("Nested/Click")
        triggerHarness.emit("First")
        await eventual("retained trigger did not emit") { replacementEvents == 2 }
        precondition(nestedEvents == 1 && triggerHarness.openings["First"] == 1)
        let stale = triggerHarness.events["First"]
        triggerCurrent = false
        stale?.yield(())
        triggerSubscriptions.stop()
        await eventual("old mount stream did not terminate") { triggerHarness.terminations["First"] == 1 }
        triggerCurrent = true
        updateTriggers(latestTrigger)
        precondition(triggerHarness.openings["First"] == 2)
        stale?.yield(())
        triggerHarness.emit("First")
        await eventual("replacement mount did not emit") { replacementEvents == 3 }
        triggerHarness.fail("First", TestError.failed)
        await eventual("trigger stream error not reported") { triggerErrors == 1 }
        triggerSubscriptions.stop()
        await eventual("active trigger stream did not terminate") { triggerHarness.terminations["First"] == 2 }
        triggerHarness.emit("First")
        try? await Task.sleep(nanoseconds: 30_000_000)
        precondition(replacementEvents == 3 && triggerErrors == 1)
        print("Typed trigger subscription lifecycle: PASS")

        let first = Storage(0.75)
        let native = Port()
        // ABA replacement must invalidate old asynchronous load results even
        // when the final asset/worker/configuration equal the original.
        func mount(_ label: String) -> RiveAssetMountID {
            .init(asset: .init(bundleURL: URL(fileURLWithPath: "/fixture"), resourceName: label), board: nil, machine: nil,
                  model: nil, preset: nil, bindings: [])
        }
        var gate = RiveMountGate()
        let oldA = gate.begin(mount("A"))
        let oldB = gate.begin(mount("B"))
        let newA = gate.begin(mount("A"))
        precondition(!gate.contains(oldA) && !gate.contains(oldB) && gate.contains(newA))
        gate.invalidate()
        precondition(!gate.contains(newA))

        let channel = RiveValueChannel(port: native.port, destination: first.destination,
            initial: .binding, onError: { fatalError(String(describing: $0)) })

        // Initial app value overwrites the authored default before exposing view.
        try await channel.initialize()
        precondition(native.value == 0.75 && native.writes == [0.75])
        channel.observe()

        // Same-value Binding replacement writes the next native value only to
        // the newest destination; existing channel is not recreated.
        let second = Storage(0.75)
        let replacement = RiveAnyBinding(
            identity: .init(path: "Progress", type: ObjectIdentifier(Float.self), initial: .binding),
            destination: second.destination, track: {}, make: { _, _ in fatalError("must reuse channel") })
        channel.replaceDestination(replacement)
        native.native(0.4)
        await eventual("native change didn't reach current target") { second.value == 0.4 }
        precondition(first.value == 0.75)

        // A late callback representing an earlier app write is not a new
        // native value: re-read the current property, don't replay the payload.
        second.value = 0.2; channel.synchronize()
        second.value = 0.8; channel.synchronize()
        let count = native.readCount
        let receivedBeforeEcho = second.received.count
        native.continuation.yield(0.2)
        native.continuation.yield(0.8)
        // The stream listener is serial. Handling the next event proves the
        // preceding echo completed, so an intermediate rewind cannot escape.
        await eventual("stream event never handled") { native.readCount > count + 1 }
        precondition(second.value == 0.8 && native.value == 0.8)
        precondition(!second.received.dropFirst(receivedBeforeEcho).contains(0.2))

        // During a suspended native read, an external edit supersedes it.
        native.holdRead = true
        native.native(0.3)
        await eventual("expected suspended read") { native.pendingRead != nil }
        second.value = 0.9; channel.synchronize()
        let receivedBeforeRead = second.received.count
        let suspendedReadCount = native.readCount
        native.pendingRead?.resume(returning: 0.3); native.pendingRead = nil
        native.continuation.yield(0.9)
        await eventual("listener never finished stale read") { native.readCount > suspendedReadCount }
        precondition(second.value == 0.9 && native.value == 0.9)
        precondition(!second.received.dropFirst(receivedBeforeRead).contains(0.3))

        channel.stop()
        native.native(0.1)
        try await Task.sleep(nanoseconds: 30_000_000)
        precondition(second.value == 0.9)

        // An external mutation during initialization must win the first render.
        let initial = Storage(0.5)
        let loadingPort = Port(); loadingPort.holdRead = true
        let loading = RiveValueChannel(port: loadingPort.port, destination: initial.destination,
            initial: .binding, onError: { fatalError(String(describing: $0)) })
        let task = Task { @MainActor in try await loading.initialize() }
        await eventual("initial read didn't suspend") { loadingPort.pendingRead != nil }
        initial.value = 0.6
        loadingPort.pendingRead?.resume(returning: 0.5); loadingPort.pendingRead = nil
        try await task.value
        try await loading.flush()
        precondition(loadingPort.value == 0.6)
        loading.stop()

        // Rive-authoritative startup uses preset value instead of app storage.
        let receiver = Storage(0.75)
        let authored = Port(); authored.value = 0.25
        let rive = RiveValueChannel(port: authored.port, destination: receiver.destination,
            initial: .rive, onError: { fatalError(String(describing: $0)) })
        try await rive.initialize()
        precondition(receiver.value == 0.75 && authored.writes.isEmpty)
        try await rive.flush()
        let newReceiver = Storage(0.75)
        rive.replaceDestination(.init(
            identity: .init(path: "Progress", type: ObjectIdentifier(Float.self), initial: .rive),
            destination: newReceiver.destination, track: {}, make: { _, _ in fatalError("must reuse channel") }))
        rive.publishInitial()
        precondition(receiver.value == 0.75 && newReceiver.value == 0.25 && authored.writes.isEmpty)
        rive.stop()

        // A canceled/failed mount that read its authored preset but never
        // completed preparation must not modify external application state.
        let cancelledReceiver = Storage(0.9)
        let cancelledPort = Port(); cancelledPort.value = 0.1
        let cancelled = RiveValueChannel(port: cancelledPort.port, destination: cancelledReceiver.destination,
            initial: .rive, onError: { fatalError(String(describing: $0)) })
        try await cancelled.initialize()
        cancelled.stop()
        cancelled.publishInitial()
        precondition(cancelledReceiver.value == 0.9 && cancelledPort.writes.isEmpty)

        // Actual Swift Observation: re-arm after each edit; no UIKit opt-in.
        let model = ObservableStorage()
        let tracked = Port()
        let destination = RiveBindingDestination<Float>(
            get: { model.value }, set: { model.value = $0 },
            observe: { callback in
                withObservationTracking { _ = model.value } onChange: { callback() }
            })
        let observing = RiveValueChannel(port: tracked.port, destination: destination,
            initial: .binding, onError: { fatalError(String(describing: $0)) })
        try await observing.initialize()
        observing.observe()
        model.value = 0.25
        await eventual("first Observation update missed") { tracked.value == 0.25 }
        model.value = 0.9
        await eventual("Observation did not re-arm") { tracked.value == 0.9 }
        tracked.native(0.7)
        await eventual("native value didn't update observable model") { model.value == 0.7 }
        observing.stop()
        print("Apple binding channel lifecycle: PASS")
    }
}
