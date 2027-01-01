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

private enum ExampleTab: String, Hashable {
    case swiftUI = "swiftui"
    case observation
    case uikit

    static var initial: Self {
        let prefix = "--example-screen="
        let argument = ProcessInfo.processInfo.arguments.first { $0.hasPrefix(prefix) }
        return argument.flatMap { Self(rawValue: String($0.dropFirst(prefix.count))) } ?? .swiftUI
    }
}

private struct ExampleRootView: View {
    // Keep normal tab navigation. UI tests can start on a specific example
    // without relying on the OS's private accessibility tab hierarchy.
    @State private var selectedTab = ExampleTab.initial
    @State private var worker: Worker?
    @State private var error: String?
    @State private var missingMetalDevice = false

    var body: some View {
        Group {
            if let worker {
                TabView(selection: $selectedTab) {
                    SwiftUIExampleView(worker: worker)
                        .tabItem { Label("SwiftUI", systemImage: "swift") }
                        .tag(ExampleTab.swiftUI)

                    SwiftUIObservationExampleView(worker: worker)
                        .tabItem { Label("Observation", systemImage: "eye") }
                        .tag(ExampleTab.observation)

                    UIKitExampleScreen(worker: worker)
                        .tabItem { Label("UIKit", systemImage: "rectangle.stack") }
                        .tag(ExampleTab.uikit)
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

