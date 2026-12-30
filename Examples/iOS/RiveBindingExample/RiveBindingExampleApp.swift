import RiveAssetRuntime
import SwiftUI

@main
struct RiveBindingExampleApp: App {
    var body: some Scene {
        WindowGroup {
            if ProcessInfo.processInfo.arguments.contains("--layout-probes") {
                LayoutProbeView()
            } else {
                ExampleRootView()
            }
        }
    }
}

private struct ExampleRootView: View {
    @State private var worker: Worker?
    @State private var error: String?
    @State private var missingMetalDevice = false

    var body: some View {
        Group {
            if let worker {
                TabView {
                    SwiftUIExampleView(worker: worker)
                        .tabItem { Label("SwiftUI", systemImage: "swift") }

                    SwiftUIObservationExampleView(worker: worker)
                        .tabItem { Label("Observation", systemImage: "eye") }

                    UIKitExampleScreen(worker: worker)
                        .tabItem { Label("UIKit", systemImage: "rectangle.stack") }
                }
            } else if let error {
                ContentUnavailableView(
                    "Could not load Rive",
                    systemImage: "exclamationmark.triangle",
                    description: Text(error)
                )
                .accessibilityIdentifier(missingMetalDevice ? "rive.worker.missingDevice" : "rive.worker.error")
            } else {
                ProgressView("Starting Rive…")
            }
        }
        .task {
            guard worker == nil else { return }
            do {
                worker = try await Worker()
            } catch WorkerError.missingDevice {
                missingMetalDevice = true
                error = WorkerError.missingDevice.localizedDescription
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}

