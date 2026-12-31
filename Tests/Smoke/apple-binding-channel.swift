// Compiled with the shared runtime implementation with the real Rive Apple SDK.
import Foundation
import RiveAssetCore
import SwiftUI
import Observation
import RiveRuntime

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
