// Compiled as Swift Testing against the shared runtime and pinned real Rive Apple SDK.
import Foundation
import Testing
@testable import RiveAssetRuntime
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
    var binding: Binding<Float> {
        .init(get: { self.value }, set: { self.received.append($0); self.value = $0 })
    }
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
private func eventual(_ description: Comment, _ test: () -> Bool) async throws {
    for _ in 0..<500 {
        if test() { return }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    try #require(test(), description)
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

private struct TestValueProperties {
    var progress: RivePropertyKey<Float> { .number("Progress") }
    var volume: RivePropertyKey<Float> { .number("Volume") }
}

private struct TestTriggerProperties {
    var first: RiveTriggerKey { .trigger("First") }
    var nested: RiveTriggerKey { .trigger("Nested/Click") }
}

@MainActor
private final class TriggerLifecycleCounts {
    var originalEvents = 0
    var replacementEvents = 0
    var nestedEvents = 0
    var triggerErrors = 0
    var triggerCurrent = true
}

@MainActor
private struct TriggerLifecycle {
    let counts: TriggerLifecycleCounts
    let triggerHarness = TriggerHarness()
    let triggerSubscriptions = RiveTriggerSubscriptions()

    func updateTriggers(_ configuration: RiveBindingConfiguration<TestTriggerProperties>) {
        let counts = self.counts
        triggerSubscriptions.update(configuration.plan.triggers, stream: triggerHarness.stream,
            isCurrent: { counts.triggerCurrent }, onDiagnostic: { _ in counts.triggerErrors += 1 })
    }
}

private struct LayoutFixture: RiveAssetFileSelection {
    var selection: RiveSelection {
        .init(resourceName: "layout_fixture",
            metadata: .init(artboards: [.init(name: "Panel", size: CGSize(width: 320, height: 540),
                timelines: [], viewModelIndex: nil, machines: [])], viewModels: [], enums: []),
            resourceNames: ["layout_fixture"], bundle: Bundle.main)
    }
}

@MainActor
@Suite(.serialized)
struct BindingChannelTests {
    private enum TestError: Error, Equatable { case failed, unexpectedFactory }

    @Test
    func sharedWorkerLifecycle() async throws {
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
        try await eventual("shared initialization did not start") { pending != nil }
        let two = Task { @MainActor in
            try await shared.resolve {
                Issue.record("duplicate worker factory")
                throw TestError.unexpectedFactory
            }
        }
        one.cancel()
        pending?.resume(returning: 7); pending = nil
        let sharedValue = try await two.value
        _ = try await one.value
        #expect(sharedValue == 7 && starts == 1 && shared.value == 7)
        let cached = try await shared.resolve {
            Issue.record("worker recreated")
            throw TestError.unexpectedFactory
        }
        #expect(cached == 7)
        try await expectFailedInitializationRetried()
        await expectOriginalWorkerSourceRetained()
    }

    private func expectFailedInitializationRetried() async throws {
        let retry = RiveAsyncValue<Int>()
        await #expect(throws: TestError.failed) {
            _ = try await retry.resolve { throw TestError.failed }
        }
        let recovered = try await retry.resolve { 9 }
        #expect(recovered == 9)
    }

    private func expectOriginalWorkerSourceRetained() async {
        // The view's original custom source is captured once. Retrying a
        // failed initialization must not substitute a closure from a later
        // SwiftUI value update, even if that update selects another asset.
        let resolver = RiveWorkerResolver()
        await #expect(throws: RiveWorkerSourceError.missingSource) {
            _ = try await resolver.resolve()
        }
        var attempts = 0
        resolver.capture(.custom { attempts += 1; throw TestError.failed })
        resolver.capture(.custom {
            Issue.record("worker source replaced")
            throw TestError.unexpectedFactory
        })
        for _ in 0..<2 {
            await #expect(throws: TestError.failed) {
                _ = try await resolver.resolve()
            }
        }
        #expect(attempts == 2 && resolver.ready == nil)
    }

    @Test
    func playbackPolicy() {
        #expect(!RivePlaybackPolicy.paused(local: nil, inherited: false,
            respectReducedMotion: nil, inheritedPolicy: false, accessibilityReduceMotion: true))
        #expect(RivePlaybackPolicy.paused(local: false, inherited: true,
            respectReducedMotion: true, inheritedPolicy: false, accessibilityReduceMotion: true))
        #expect(!RivePlaybackPolicy.paused(local: false, inherited: true,
            respectReducedMotion: false, inheritedPolicy: true, accessibilityReduceMotion: true))
        #expect(RivePlaybackPolicy.paused(local: nil, inherited: true,
            respectReducedMotion: false, inheritedPolicy: false, accessibilityReduceMotion: false))
    }

    @Test
    func mountOwnershipAndLoadFailure() async throws {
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
        #expect(failures == 0 && presentation.isOwner(newOwner))
        if case .loading = presentation.visibleContent {} else { Issue.record("stale load state") }
        presentation.publish(.failed(TestError.failed), owner: newOwner)
        try await eventual("current failure was not reported") { failures == 1 }
        presentation.deactivate(newOwner)
        if case .loading = presentation.visibleContent {} else { Issue.record("dismantled state visible") }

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
        try await eventual("load failure did not arrive") { loadFailures == 1 }
        attemptLoad()
        try? await Task.sleep(nanoseconds: 40_000_000)
        #expect(loadAttempts == 1 && loadFailures == 1 && diagnostics == 0)
        failedSession.cancel()
        attemptLoad()
        try await eventual("explicit remount did not retry the original worker source") { loadFailures == 2 }
        #expect(loadAttempts == 2 && diagnostics == 0)
        failedSession.cancel()
    }

    #if canImport(AppKit)
    @Test
    func actualSwiftUILayout() {
        // The native SwiftUI layout engine, not just arithmetic, must honor
        // authored natural size and both unconstrained one-axis proposals.
        _ = NSApplication.shared
        let animation = RiveAssetView(LayoutFixture(), worker: .custom { throw TestError.failed })
            .onFailure { _ in }
        func layout<V: View>(_ view: V, expected: CGSize) {
            let host = NSHostingView(rootView: view)
            let size = host.fittingSize
            #expect(size.width.isFinite && size.height.isFinite)
            #expect(abs(size.width - expected.width) <= 1 && abs(size.height - expected.height) <= 1,
                         "Expected layout \(expected), got \(size)")
        }
        #expect(animation.size == CGSize(width: 320, height: 540))
        layout(animation, expected: .init(width: 320, height: 540))
        layout(animation.resizable().scaledToFit().frame(width: 160), expected: .init(width: 160, height: 270))
        layout(animation.resizable().scaledToFit().frame(height: 270), expected: .init(width: 160, height: 270))
        layout(animation.resizable().frame(width: 160, height: 100), expected: .init(width: 160, height: 100))
        layout(animation.resizable().scaledToFill().frame(width: 160, height: 100).clipped(),
               expected: .init(width: 160, height: 100))
    }
    #endif

    @Test
    func typedTriggerSubscriptionLifecycle() async throws {
        // Typed trigger subscriptions are edge events, not values. The path
        // inventory and latest closures are independent of the native mount.
        let triggerBase: RiveBindingConfiguration<TestTriggerProperties> = .init(properties: TestTriggerProperties(),
            plan: RiveBindingPlan(selection: LayoutFixture().selection, model: "Controls", preset: .authoredDefault))
        let counts = TriggerLifecycleCounts()
        let firstTrigger = triggerBase.onTrigger(\.first) { counts.originalEvents += 1 }
        let latestTrigger = firstTrigger.onTrigger(\.first) { counts.replacementEvents += 1 }
        let nestedTrigger = latestTrigger.onTrigger(\.nested) { counts.nestedEvents += 1 }
        #expect(latestTrigger.plan.triggers.count == 1 && nestedTrigger.plan.triggers.count == 2)
        #expect(triggerBase.plan.mountID() == nestedTrigger.plan.mountID())
        let lifecycle = TriggerLifecycle(counts: counts)
        try await expectInitialTrigger(firstTrigger, lifecycle: lifecycle)
        try await expectReplacementAndNestedTriggers(latestTrigger, nested: nestedTrigger, lifecycle: lifecycle)
        try await expectRemovedTrigger(latestTrigger, lifecycle: lifecycle)
        try await expectRemountAndStop(latestTrigger, lifecycle: lifecycle)
    }

    private func expectInitialTrigger(
        _ firstTrigger: RiveBindingConfiguration<TestTriggerProperties>,
        lifecycle: TriggerLifecycle
    ) async throws {
        let counts = lifecycle.counts
        lifecycle.updateTriggers(firstTrigger)
        await Task.yield()
        #expect(counts.originalEvents == 0 && lifecycle.triggerHarness.openings["First"] == 1)
        lifecycle.triggerHarness.emit("First"); lifecycle.triggerHarness.emit("First")
        try await eventual("two trigger emissions were not delivered") { counts.originalEvents == 2 }
    }

    private func expectReplacementAndNestedTriggers(
        _ latestTrigger: RiveBindingConfiguration<TestTriggerProperties>,
        nested nestedTrigger: RiveBindingConfiguration<TestTriggerProperties>,
        lifecycle: TriggerLifecycle
    ) async throws {
        let counts = lifecycle.counts
        lifecycle.updateTriggers(latestTrigger)
        lifecycle.updateTriggers(nestedTrigger)
        let expectedOpenings: [String: Int] = ["First": 1, "Nested/Click": 1]
        #expect(lifecycle.triggerHarness.openings == expectedOpenings)
        lifecycle.triggerHarness.emit("First"); lifecycle.triggerHarness.emit("Nested/Click")
        try await eventual("latest or nested trigger callback missing") { counts.replacementEvents == 1 && counts.nestedEvents == 1 }
        #expect(counts.originalEvents == 2)
    }

    private func expectRemovedTrigger(
        _ latestTrigger: RiveBindingConfiguration<TestTriggerProperties>,
        lifecycle: TriggerLifecycle
    ) async throws {
        let counts = lifecycle.counts
        lifecycle.updateTriggers(latestTrigger)
        try await eventual("removed path did not cancel its stream") { lifecycle.triggerHarness.terminations["Nested/Click"] == 1 }
        lifecycle.triggerHarness.emit("Nested/Click")
        lifecycle.triggerHarness.emit("First")
        try await eventual("retained trigger did not emit") { counts.replacementEvents == 2 }
        #expect(counts.nestedEvents == 1 && lifecycle.triggerHarness.openings["First"] == 1)
    }

    private func expectRemountAndStop(
        _ latestTrigger: RiveBindingConfiguration<TestTriggerProperties>,
        lifecycle: TriggerLifecycle
    ) async throws {
        let counts = lifecycle.counts
        let stale = lifecycle.triggerHarness.events["First"]
        counts.triggerCurrent = false
        stale?.yield(())
        lifecycle.triggerSubscriptions.stop()
        try await eventual("old mount stream did not terminate") { lifecycle.triggerHarness.terminations["First"] == 1 }
        counts.triggerCurrent = true
        lifecycle.updateTriggers(latestTrigger)
        #expect(lifecycle.triggerHarness.openings["First"] == 2)
        stale?.yield(())
        lifecycle.triggerHarness.emit("First")
        try await eventual("replacement mount did not emit") { counts.replacementEvents == 3 }
        lifecycle.triggerHarness.fail("First", TestError.failed)
        try await eventual("trigger stream error not reported") { counts.triggerErrors == 1 }
        lifecycle.triggerSubscriptions.stop()
        try await eventual("active trigger stream did not terminate") { lifecycle.triggerHarness.terminations["First"] == 2 }
        lifecycle.triggerHarness.emit("First")
        try? await Task.sleep(nanoseconds: 30_000_000)
        #expect(counts.replacementEvents == 3 && counts.triggerErrors == 1)
    }

    @Test
    func mountGateInvalidatesABA() {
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
        #expect(!gate.contains(oldA) && !gate.contains(oldB) && gate.contains(newA))
        gate.invalidate()
        #expect(!gate.contains(newA))
    }

    @Test
    func repeatedBindingRetainsOnlyLatestDestination() async throws {
        let plan = RiveBindingPlan(selection: LayoutFixture().selection, model: "Controls", preset: .authoredDefault)
        let base = RiveBindingConfiguration(properties: TestValueProperties(), plan: plan)
        let first = Storage(0.25)
        let second = Storage(0.5)
        let latest = Storage(0.75)
        let volume = Storage(0.1)
        let original = bindFloat(\.progress, to: first, in: base)
        let repeated = bindFloat(\.progress, to: second, in: original)
        let independent = bindFloat(\.volume, to: volume, in: repeated)
        let final = bindFloat(\.progress, to: latest, in: independent)

        expectSingleBindingCounts(original, repeated)
        expectLatestBindingPlan(independent, final)
        try expectIndependentBinding(final, volume: volume)
        try await expectLatestBindingSync(final, first: first, second: second, latest: latest, volume: volume)
    }

    private func bindFloat(
        _ key: KeyPath<TestValueProperties, RivePropertyKey<Float>>,
        to storage: Storage, in configuration: RiveBindingConfiguration<TestValueProperties>
    ) -> RiveBindingConfiguration<TestValueProperties> {
        configuration.bind(key, to: storage.binding)
    }

    private func expectSingleBindingCounts(
        _ original: RiveBindingConfiguration<TestValueProperties>,
        _ repeated: RiveBindingConfiguration<TestValueProperties>
    ) {
        let originalCount: Int = original.plan.bindings.count
        let repeatedCount: Int = repeated.plan.bindings.count
        #expect(originalCount == 1)
        #expect(repeatedCount == 1)
    }

    private func expectLatestBindingPlan(
        _ independent: RiveBindingConfiguration<TestValueProperties>,
        _ final: RiveBindingConfiguration<TestValueProperties>
    ) {
        let paths: [String] = final.plan.bindings.map { $0.identity.path }
        let independentMountID: RiveAssetMountID = independent.plan.mountID()
        let finalMountID: RiveAssetMountID = final.plan.mountID()
        #expect(paths == ["Progress", "Volume"])
        #expect(independentMountID == finalMountID)
    }

    private func expectIndependentBinding(
        _ configuration: RiveBindingConfiguration<TestValueProperties>,
        volume: Storage
    ) throws {
        let independent = try #require(configuration.plan.bindings.first { $0.identity.path == "Volume" })
        let other = try #require(independent.destination as? RiveBindingDestination<Float>)
        #expect(other.get() == volume.value)
    }

    private func latestBindingChannel(
        _ configuration: RiveBindingConfiguration<TestValueProperties>,
        native: Port
    ) throws -> RiveValueChannel<Float> {
        let binding = try #require(configuration.plan.bindings.first { $0.identity.path == "Progress" })
        let destination = try #require(binding.destination as? RiveBindingDestination<Float>)
        return RiveValueChannel(port: native.port, destination: destination,
            initial: binding.identity.initial, onError: { Issue.record("Unexpected binding error: \($0)") })
    }

    private func expectLatestBindingSync(
        _ configuration: RiveBindingConfiguration<TestValueProperties>,
        first: Storage, second: Storage, latest: Storage, volume: Storage
    ) async throws {
        let native = Port()
        let channel = try latestBindingChannel(configuration, native: native)
        try await channel.initialize()
        #expect(native.writes == [0.75])
        channel.observe()
        native.native(0.4)
        try await eventual("native change did not reach latest binding") { latest.value == 0.4 }
        #expect(first.value == 0.25 && second.value == 0.5 && volume.value == 0.1)
        #expect(first.received.isEmpty && second.received.isEmpty)
        channel.stop()
    }

    @Test
    func bindingDestinationAndStaleNativeEvents() async throws {
        let first = Storage(0.75)
        let native = Port()
        let channel = RiveValueChannel(port: native.port, destination: first.destination,
            initial: .binding, onError: { Issue.record("Unexpected binding error: \($0)") })

        // Initial app value overwrites the authored default before exposing view.
        try await channel.initialize()
        #expect(native.value == 0.75 && native.writes == [0.75])
        channel.observe()

        // Same-value Binding replacement writes the next native value only to
        // the newest destination; existing channel is not recreated.
        let second = Storage(0.75)
        let replacement = RiveAnyBinding(
            identity: .init(path: "Progress", type: ObjectIdentifier(Float.self), initial: .binding),
            destination: second.destination, track: {}, make: { _, _ in
                Issue.record("must reuse channel")
                return channel
            })
        channel.replaceDestination(replacement)
        native.native(0.4)
        try await eventual("native change didn't reach current target") { second.value == 0.4 }
        #expect(first.value == 0.75)

        try await expectStaleWriteEchoes(channel, native: native, second: second)
        try await expectSuspendedReadSuperseded(channel, native: native, second: second)

        channel.stop()
        native.native(0.1)
        try await Task.sleep(nanoseconds: 30_000_000)
        #expect(second.value == 0.9)
    }

    private func expectStaleWriteEchoes(
        _ channel: RiveValueChannel<Float>,
        native: Port,
        second: Storage
    ) async throws {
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
        try await eventual("stream event never handled") { native.readCount > count + 1 }
        #expect(second.value == 0.8 && native.value == 0.8)
        #expect(!second.received.dropFirst(receivedBeforeEcho).contains(0.2))
    }

    private func expectSuspendedReadSuperseded(
        _ channel: RiveValueChannel<Float>,
        native: Port,
        second: Storage
    ) async throws {
        // During a suspended native read, an external edit supersedes it.
        native.holdRead = true
        native.native(0.3)
        try await eventual("expected suspended read") { native.pendingRead != nil }
        second.value = 0.9; channel.synchronize()
        let receivedBeforeRead = second.received.count
        let suspendedReadCount = native.readCount
        native.pendingRead?.resume(returning: 0.3); native.pendingRead = nil
        native.continuation.yield(0.9)
        try await eventual("listener never finished stale read") { native.readCount > suspendedReadCount }
        #expect(second.value == 0.9 && native.value == 0.9)
        #expect(!second.received.dropFirst(receivedBeforeRead).contains(0.3))
    }

    @Test
    func externalEditWinsInitialization() async throws {
        // An external mutation during initialization must win the first render.
        let initial = Storage(0.5)
        let loadingPort = Port(); loadingPort.holdRead = true
        let loading = RiveValueChannel(port: loadingPort.port, destination: initial.destination,
            initial: .binding, onError: { Issue.record("Unexpected binding error: \($0)") })
        let task = Task { @MainActor in try await loading.initialize() }
        try await eventual("initial read didn't suspend") { loadingPort.pendingRead != nil }
        initial.value = 0.6
        loadingPort.pendingRead?.resume(returning: 0.5); loadingPort.pendingRead = nil
        try await task.value
        try await loading.flush()
        #expect(loadingPort.value == 0.6)
        loading.stop()
    }

    @Test
    func authoredPresetAndDestinationReplacement() async throws {
        // Rive-authoritative startup uses preset value instead of app storage.
        let receiver = Storage(0.75)
        let authored = Port(); authored.value = 0.25
        let rive = RiveValueChannel(port: authored.port, destination: receiver.destination,
            initial: .rive, onError: { Issue.record("Unexpected binding error: \($0)") })
        try await rive.initialize()
        #expect(receiver.value == 0.75 && authored.writes.isEmpty)
        try await rive.flush()
        let newReceiver = Storage(0.75)
        rive.replaceDestination(.init(
            identity: .init(path: "Progress", type: ObjectIdentifier(Float.self), initial: .rive),
            destination: newReceiver.destination, track: {}, make: { _, _ in
                Issue.record("must reuse channel")
                return rive
            }))
        rive.publishInitial()
        #expect(receiver.value == 0.75 && newReceiver.value == 0.25 && authored.writes.isEmpty)
        rive.stop()
    }

    @Test
    func canceledMountDoesNotPublishPreset() async throws {
        // A canceled/failed mount that read its authored preset but never
        // completed preparation must not modify external application state.
        let cancelledReceiver = Storage(0.9)
        let cancelledPort = Port(); cancelledPort.value = 0.1
        let cancelled = RiveValueChannel(port: cancelledPort.port, destination: cancelledReceiver.destination,
            initial: .rive, onError: { Issue.record("Unexpected binding error: \($0)") })
        try await cancelled.initialize()
        cancelled.stop()
        cancelled.publishInitial()
        #expect(cancelledReceiver.value == 0.9 && cancelledPort.writes.isEmpty)
    }

    @Test
    func observationRearms() async throws {
        // Actual Swift Observation: re-arm after each edit; no UIKit opt-in.
        let model = ObservableStorage()
        let tracked = Port()
        let destination = RiveBindingDestination<Float>(
            get: { model.value }, set: { model.value = $0 },
            observe: { callback in
                withObservationTracking { _ = model.value } onChange: { callback() }
            })
        let observing = RiveValueChannel(port: tracked.port, destination: destination,
            initial: .binding, onError: { Issue.record("Unexpected binding error: \($0)") })
        try await observing.initialize()
        observing.observe()
        model.value = 0.25
        try await eventual("first Observation update missed") { tracked.value == 0.25 }
        model.value = 0.9
        try await eventual("Observation did not re-arm") { tracked.value == 0.9 }
        tracked.native(0.7)
        try await eventual("native value didn't update observable model") { model.value == 0.7 }
        observing.stop()
    }
}
