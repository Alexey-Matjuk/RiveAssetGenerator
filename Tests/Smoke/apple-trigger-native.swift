import Foundation
import Testing
@testable import RiveAssetRuntime
import RiveRuntime

@available(macOS 14, *)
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
        var original = 0, replacement = 0, diagnostics = 0
        triggers.update([.init(key: key, callback: { original += 1 })],
            stream: { $0.stream(vm) }, isCurrent: { true }, onDiagnostic: { error in diagnostics += 1; print(error) })
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(original == 0, "Synthetic initial trigger")
        let machine = try await board.createStateMachine("State Machine 1", binding: vm)
        machine.advance(by: 0)
        machine.advance(by: 0.7)
        machine.advance(by: 0.1)
        for _ in 0..<100 {
            if original > 0 { break }
            try await Task.sleep(nanoseconds: 20_000_000)
            machine.advance(by: 0.016)
        }
        print("Authored machine trigger count: \(original)")
        #expect(original == 1 && diagnostics == 0)
        triggers.update([.init(key: key, callback: { replacement += 1 })],
            stream: { _ in
                Issue.record("Native stream recreated")
                return AsyncThrowingStream { $0.finish() }
            }, isCurrent: { true },
            onDiagnostic: { _ in diagnostics += 1 })
        for expected in 1...2 {
            vm.fire(trigger: TriggerProperty(path: "trigger"))
            for _ in 0..<100 {
                if replacement == expected { break }
                machine.advance(by: 0.016)
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            #expect(replacement == expected && original == 1)
        }
        triggers.stop()
        vm.fire(trigger: TriggerProperty(path: "trigger"))
        machine.advance(by: 0.016)
        try await Task.sleep(nanoseconds: 100_000_000)
        #expect(replacement == 2 && diagnostics == 0)
    }
}
