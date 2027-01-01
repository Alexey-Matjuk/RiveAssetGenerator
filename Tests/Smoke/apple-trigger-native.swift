import Foundation
import Testing
@testable import RiveAssetRuntime
import RiveRuntime

@MainActor
@Suite(.serialized)
struct NativeTriggerTests {
    @Test
    func authoredTriggerAndCallbackLifecycle() async throws {
        let fixture = try #require(Bundle.module.url(forResource: "data_binding_test_triggers", withExtension: "riv"))
        let data = try Data(contentsOf: fixture)
        let worker = try await Worker()
        let file = try await File(source: .data(data), worker: worker)
        let vm = try await file.createViewModelInstance(.viewModelDefault(from: .name("vm_root")))
        let board = try await file.createArtboard("root")
        let triggers = RiveTriggerSubscriptions()
        let key = RiveTriggerKey.trigger("trigger")
        let counts = TriggerCounts()
        let machine = try await expectAuthoredTrigger(board: board, vm: vm, triggers: triggers, key: key, counts: counts)
        replaceCallback(triggers, key: key, counts: counts)
        try await expectReplacementEvents(vm: vm, machine: machine, counts: counts)

        triggers.stop()
        vm.fire(trigger: TriggerProperty(path: "trigger"))
        machine.advance(by: 0.016)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(counts.replacement == 2 && counts.diagnostics == 0)
    }

    @MainActor
    private final class TriggerCounts {
        var original = 0
        var replacement = 0
        var diagnostics = 0
    }

    private func expectAuthoredTrigger(
        board: RiveRuntime.Artboard,
        vm: RiveRuntime.ViewModelInstance,
        triggers: RiveTriggerSubscriptions,
        key: RiveTriggerKey,
        counts: TriggerCounts
    ) async throws -> RiveRuntime.StateMachine {
        triggers.update([.init(key: key, callback: { counts.original += 1 })],
            stream: { $0.stream(vm) }, isCurrent: { true }, onDiagnostic: { error in counts.diagnostics += 1; print(error) })
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(counts.original == 0, "Synthetic initial trigger")
        let machine = try await board.createStateMachine("State Machine 1", binding: vm)
        machine.advance(by: 0)
        machine.advance(by: 0.7)
        machine.advance(by: 0.1)
        for _ in 0..<100 {
            if counts.original > 0 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
            machine.advance(by: 0.016)
        }
        print("Authored machine trigger count: \(counts.original)")
        #expect(counts.original == 1 && counts.diagnostics == 0)
        return machine
    }

    private func replaceCallback(
        _ triggers: RiveTriggerSubscriptions,
        key: RiveTriggerKey,
        counts: TriggerCounts
    ) {
        triggers.update([.init(key: key, callback: { counts.replacement += 1 })],
            stream: { _ in
                Issue.record("Native stream recreated")
                return AsyncThrowingStream { $0.finish() }
            }, isCurrent: { true },
            onDiagnostic: { _ in counts.diagnostics += 1 })
    }

    private func expectReplacementEvents(
        vm: RiveRuntime.ViewModelInstance,
        machine: RiveRuntime.StateMachine,
        counts: TriggerCounts
    ) async throws {
        for expected in 1...2 {
            vm.fire(trigger: TriggerProperty(path: "trigger"))
            for _ in 0..<100 {
                if counts.replacement == expected { break }
                machine.advance(by: 0.016)
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            #expect(counts.replacement == expected && counts.original == 1)
        }
    }
}
