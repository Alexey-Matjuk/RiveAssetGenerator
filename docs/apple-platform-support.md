# Apple platform support

The generated Swift playback and binding APIs use the official Rive Apple
runtime. The following deployment targets match the
[Rive SDK 6.32.1 package manifest](https://github.com/rive-app/rive-ios/blob/6.32.1/Package.swift).

| App platform | Playback and SwiftUI `Binding` | Observation model/key-path binding | Rendering view adapters |
| --- | --- | --- | --- |
| iOS / iPadOS | 14.0 | 17.0 | `RiveAssetView`, `RiveAssetUIView` |
| macOS | 13.1 | 14.0 | `RiveAssetView` (native AppKit representable) |
| tvOS | 16.0 | 17.0 | `RiveAssetView`, `RiveAssetUIView` |
| visionOS | 1.0 | 1.0 | `RiveAssetView`, `RiveAssetUIView` |
| Mac Catalyst | 14.0 | 17.0 | `RiveAssetView`, `RiveAssetUIView` |

The `RiveAssetRuntime` product provides `RiveAssetUIView` when UIKit is available. On native macOS,
the SwiftUI adapter wraps the SDK's native AppKit renderer. Both shared runtime views use the official rendering surface and a lazily
resolved process-wide worker by default. Pass `worker: .custom(worker)` to
reuse an app-owned worker, or `worker: .custom { try await Worker() }` for a
dedicated lazy worker.
Continuous model binding on UIKit uses the Swift Observation convenience;
a SwiftUI `Binding` passed into UIKit needs an explicit configuration
refresh instead, because UIKit does not observe that SwiftUI storage.

The newer Observation overload is availability-gated; it does not raise the
minimum deployment target for plain playback or SwiftUI's `Binding`.
watchOS is not listed because the official Rive XCFramework does not provide
a watchOS runtime slice. Link `RiveAssetCore` for generated resources and metadata without the renderer;
link `RiveAssetRuntime` for playback and data binding. Generated targets contain
asset-specific declarations only; common source is compiled in the two library
modules.

## Build host versus app deployment

The build tool requires Swift 6.2+ and a host supported by that toolchain.
For Xcode integration, use Xcode 26 or newer: the
[Xcode 26 release notes](https://developer.apple.com/documentation/xcode-release-notes/xcode-26-release-notes)
confirm Swift 6.2 and minimum host macOS Sequoia 15.6. Later Xcode versions
have their own host requirements. Xcode 26 supports on-device iOS debugging
from iOS 15; the iOS 14 library deployment floor does not imply device
support in current Xcode.
The CLI runs on the build host, not the iOS, tvOS, visionOS or macOS app.
Both the source and binary-plugin package manifests permit a macOS 13.1 app
deployment target. This is not a claim that current Xcode or Swift 6.2+
can run on a macOS 13.1 build host. Use the toolchain's own host
requirements.

## Verification

The Apple smoke suite compiles the actual generated source and a separate
consumer against the checksum-verified SDK binary slices for iOS/tvOS/visionOS
device and simulator, native macOS and Mac Catalyst at the listed playback
floors, and checks guarded Observation convenience calls. Ordinary macOS
CI tests the runner architecture for universal slices; the full manual CI
also tests Intel. These are compilation, API-availability and
resource-bundle checks, not evidence of on-device rendering or simulator
UI behavior for each OS.


See [Apple view API](apple-view-api.md) for sizing, playback policy, placeholders and diagnostics.
