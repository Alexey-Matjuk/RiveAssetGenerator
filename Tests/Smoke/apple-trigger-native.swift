import Foundation
import RiveRuntime

@main enum NativeTriggerTest {
    @MainActor static func main() async throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1]))
        let worker: Worker
        do { worker = try await Worker() }
        catch WorkerError.missingDevice {
            print("Native Trigger smoke: SKIP (SDK reports no Metal device)")
            return
        }
        let file = try await File(source: .data(data), worker: worker)
        let vm = try await file.createViewModelInstance(.viewModelDefault(from: .name("vm_root")))
        let board = try await file.createArtboard("root")
        let triggers = RiveTriggerSubscriptions()
        let key = RiveTriggerKey.trigger("trigger")
        var original = 0, replacement = 0, diagnostics = 0
        triggers.update([.init(key: key, callback: { original += 1 })],
            stream: { $0.stream(vm) }, isCurrent: { true }, onDiagnostic: { error in diagnostics += 1; print(error) })
        try await Task.sleep(nanoseconds: 100_000_000)
        precondition(original == 0, "Synthetic initial trigger")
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
        precondition(original == 1 && diagnostics == 0)
        triggers.update([.init(key: key, callback: { replacement += 1 })],
            stream: { _ in fatalError("Native stream recreated") }, isCurrent: { true },
            onDiagnostic: { _ in diagnostics += 1 })
        for expected in 1...2 {
            vm.fire(trigger: TriggerProperty(path: "trigger"))
            for _ in 0..<100 {
                if replacement == expected { break }
                machine.advance(by: 0.016)
                try await Task.sleep(nanoseconds: 20_000_000)
            }
            precondition(replacement == expected && original == 1)
        }
        triggers.stop()
        vm.fire(trigger: TriggerProperty(path: "trigger"))
        machine.advance(by: 0.016)
        try await Task.sleep(nanoseconds: 100_000_000)
        precondition(replacement == 2 && diagnostics == 0)
        print("Actual Rive ViewModel Trigger authored event + repeated stream emissions + callback replacement/cancel: PASS")
    }
}
