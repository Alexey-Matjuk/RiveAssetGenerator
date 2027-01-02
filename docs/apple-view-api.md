# Apple view API

The `RiveAssetRuntime` product provides a SwiftUI view and a native UIKit
view. Both use the official Rive renderer and share its Worker by default.
The generated asset selection determines the authored dimensions before
the asynchronous load; no synchronous Rive file parsing is needed.

## SwiftUI sizing

Like a non-resizable image, the view initially has its authored size.
A file selection uses its default artboard, an artboard selection uses that
board, and a State Machine selection uses its owning board.

```swift
RiveAssetView(.openingPanel)
RiveAssetView(.openingPanel.panel).resizable().scaledToFit()
RiveAssetView(.openingPanel.panel.main)
    .resizable()
    .scaledToFit()
    .frame(width: 160)
```

`resizable()` makes the view accept the surrounding layout proposal while
retaining an authored ideal size for standard SwiftUI aspect-ratio modifiers.
With explicit width and height, the resizable view accepts that rectangle.
Use SwiftUI's `.clipped()` after `.scaledToFill()` and a frame if you want
to clip the excess. With a one-axis proposal, use `.scaledToFit()` to
derive the other axis from the authored aspect ratio.

The SDK's `Fit` is independent of SwiftUI layout: it controls how the Rive
art is drawn within the view's final rectangle.

```swift
RiveAssetView(.openingPanel.panel.main)
    .resizable()
    .fit(.cover(alignment: .center))
    .frame(width: 160, height: 100)
```

## Playback and environment

The view exposes the SDK's native `FrameRate`, `Fit` and color types.
The SDK's default frame rate is unchanged. The optional VoiceOver semantics
modifier is available on UIKit platforms; keyboard focus is delegated to the
SDK's native SwiftUI representable on both UIKit and AppKit.

```swift
VStack {
    RiveAssetView(.openingPanel)
        .frameRate(.fps(30))
        .paused(false)
    RiveAssetView(.openingPanel.panel.main)
        .respectReducedMotion(false)
}
.riveFrameRate(.range(minimum: 15, maximum: 60, preferred: nil))
.rivePaused()
.riveRespectReducedMotion()
```

The environment sets group defaults. A local `.frameRate(...)` or
`.paused(...)` overrides the corresponding inherited value. Local
`.respectReducedMotion(false)` opts out of the group's reduced-motion
policy, which is disabled by default. Effective pause is the manually
selected pause value OR the opt-in policy when system Reduce Motion is on.
Fit, Worker, and background color are not environment settings.

```swift
RiveAssetView(.openingPanel)
    .backgroundColor(.init(red: 0, green: 0, blue: 0, alpha: 0))
    .keyboardFocused(true) { action, succeeded in
        print(action, succeeded)
    }
```

Changing layout, frame rate, pause, native fit, or background color does
not independently reload the file, recreate the Worker, or reconnect bindings.

## Loading and diagnostics

```swift
RiveAssetView(.openingPanel)
    .placeholder { ProgressView() }
    .onLoadStateChange { state in /* loading, ready, or failed */ }
    .onFailure { error in print("Could not prepare Rive:", error) }
    .onDiagnostic { error in print("Rive diagnostic:", error) }
```

The placeholder appears during Worker and Rive preparation. A load failure
removes the placeholder and reports the error. `.onLoadStateChange`
observes `.loading`, `.ready`, and `.failed(error)`. Ready means the
native Rive configuration is prepared and initial binding writes are
submitted, not a guarantee that a first frame has already drawn.
Errors after preparation, including binding-stream or renderer diagnostics,
do not turn the ready view into a failed load. The optional initializer
`onError` remains a fallback for callbacks not handled separately. By default,
recoverable failures and diagnostics are logged with the platform logger,
not thrown from the view.

To retry a failed preparation, mount a new SwiftUI view identity (for
example, `.id(retryCount)`). Updating a binding, fit, or pause does not
silently retry a failed load. The shared Worker cache can retry if a prior
initialization failed.

## UIKit

```swift
let animation = RiveAssetUIView(RiveAssets.openingPanel.panel.main)
animation.fit = .contain(alignment: .center)
animation.frameRate = .fps(30)
animation.isPaused = false
animation.respectReducedMotion = true
let spinner = UIActivityIndicatorView(style: .medium)
spinner.startAnimating()
animation.placeholderView = spinner
animation.onFailure = { error in print(error) }
animation.onDiagnostic = { error in print(error) }

view.addSubview(animation)
```

The view's `intrinsicContentSize` and `size` are the authored dimensions
before load. Auto Layout constraints can override either axis; selecting
another artboard invalidates intrinsic size when needed. Set
`riveBackgroundColor` for the artwork's SDK background, separately from
UIView's background. `semantics`, `becomeKeyboardResponder()`, and
`resignKeyboardResponder()` use native UIKit SDK controls. The keyboard
methods return false when the renderer is not yet available.

UIKit does not inherit SwiftUI environment settings. Its load state and
callbacks are per-view. Calling `configure` changes the asset or binding
configuration; it does not change the Worker chosen at initialization.

For one-shot ViewModel Trigger callbacks alongside value bindings, see [Observe ViewModel Triggers](apple-triggers.md).
