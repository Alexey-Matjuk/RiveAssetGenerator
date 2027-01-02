# Observe ViewModel Triggers

Import declarations are omitted from snippets for readability; see the full [iOS example](../Examples/iOS/README.md) for runnable source.

A Trigger is a one-shot event in an authored Rive ViewModel. It is not a
persistent Boolean or a two-way value. The generated Swift catalog exposes
a `RiveTriggerKey` for each supported, unambiguous Trigger property.

## Author the signal in Rive

1. In the ViewModel associated with the artboard, add a property of type
   Trigger, for example `Button Pressed`.
2. In the State Machine, attach a Listener to the button target and choose
   the pointer action you want (for example, release). Add an action that
   sets/fires the ViewModel Trigger property. Alternatively, on a State or
   Transition, use the **Fire** selector to choose that ViewModel Trigger.
3. Export the updated `.riv` file and rebuild the consuming target so the
   generated keys reflect its actual ViewModel schema.

See the official [Data Binding overview](https://rive.app/docs/editor/data-binding/overview),
[State Machine overview](https://rive.app/docs/editor/state-machine/state-machine),
[State/Transition Fire selector](https://rive.app/docs/editor/events/overview#transition--state).
Use a ViewModel Trigger rather than a General Rive Event or State Machine input; these are distinct Rive features.

## SwiftUI

Select the typed ViewModel and optionally its named authored instance,
then attach an event callback. This sample assumes that the actual file
contains the generated symbols shown.

```swift
@State private var count = 0

var body: some View {
    VStack {
        RiveAssetView(
            RiveAssets.chest.panel.main
                .viewModel(\.chest, instance: \.closed)
                .onTrigger(\.buttonPressed) { count += 1 }
        )
        .resizable()
        .scaledToFit()

        Text("Pressed: \(count)")
    }
}
```

A trigger-only configuration is valid; there is no requirement to
bind a value. The callback runs on the main actor. A nested ViewModel
property and ordinary value bindings can be combined in the same
configuration:

```swift
RiveAssetView(
    RiveAssets.chest.panel.main
        .viewModel(\.chest)
        .bind(\.progress, to: $progress)
        .onTrigger(\.buttonPressed) { print("Pressed") }
        .onTrigger(\.child.childFired) { print("Child fired") }
)
```

The compiler rejects triggers from a different generated ViewModel, a
regular value property passed to `onTrigger`, or a Trigger passed to the
value-only `bind` API.

## UIKit

```swift
let view = RiveAssetUIView(
    RiveAssets.chest.panel.main
        .viewModel(\.chest)
        .onTrigger(\.buttonPressed) { [weak self] in
            self?.didPressButton()
        }
)
view.onDiagnostic = { error in print(error) }
```

## Event lifetime

The runtime subscribes to the exact ViewModel instance used for that
State Machine through the official SDK's Trigger stream before rendering.
Every emission from that stream calls the handler once: no initial
synthetic value, equality suppression or Boolean conversion.

The callbacks follow the view's mount lifetime. Updating the callback in
a SwiftUI re-render or UIKit configuration replaces only the handler;
adding or removing a Trigger path on the same asset/model/instance selection
updates its subscription without recreating the file, the Worker or the ViewModel
instance. Registering the
same Trigger path more than once uses the last callback, consistent with
ordinary bindings. Removed paths and old mounts are canceled; late events
from them are ignored. Stream failures are reported through
`onDiagnostic`, not as a new view load failure.

This API observes Trigger emissions. To explicitly fire a trigger from
native SDK code, use the official SDK's ViewModelInstance API.
