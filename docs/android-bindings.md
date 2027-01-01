# Android typed bindings

See the [shared comparison setup](bindings.md) for the asset, binding semantics, supported types and code counts. TypeRive uses one active binding per property; see [repeated bindings and developer warnings](bindings.md#repeated-bindings).

## Jetpack Compose

### Shared app state and native controls (both alternatives)

```kotlin
import androidx.compose.runtime.*
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.ui.Modifier
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import app.rive.rememberRiveWorker

@Composable
fun RatingScreen() {
    val worker = rememberRiveWorker()
    val rating = remember { mutableFloatStateOf(3f) }
    Column {
        Box(Modifier.fillMaxWidth().aspectRatio(2f), propagateMinConstraints = true) {
            GeneratedRating(worker, rating) // Or NativeRating(worker, rating)
        }
        Slider(value = rating.floatValue,
            onValueChange = { rating.floatValue = it },
            valueRange = 0f..5f)
        Text(rating.floatValue.toString())
    }
}
```

### Generated API

```kotlin
import androidx.compose.runtime.*
import app.rive.core.CommandQueue

import io.github.alexeymatjuk.riveassets.runtime.RiveAssetView
import rive.generated.RiveAssets
import rive.generated.RiveAssets.RatingAnimationAll.BindingSchemas.RatingAnimationProperties
import rive.generated.RiveAssets.RatingAnimationAll.BindingSchemas.RatingAnimationViewModels
import io.github.alexeymatjuk.riveassets.runtime.viewModel

@Composable
fun GeneratedRating(worker: CommandQueue, rating: MutableState<Float>) {
    RiveAssetView(
        RiveAssets.RatingAnimationAll.Simple.StateMachine1
            .viewModel(RatingAnimationViewModels::ratingAnimation)
            .bind(RatingAnimationProperties::numberStar, to = rating),
        worker
    )
}
```

### Native SDK equivalent

```kotlin
import androidx.compose.runtime.*
import app.rive.core.CommandQueue

import app.rive.Rive
import app.rive.RiveFileSource
import app.rive.Result
import app.rive.ViewModelSource
import app.rive.rememberRiveFile
import app.rive.rememberArtboardResult
import app.rive.rememberStateMachineResult
import app.rive.rememberViewModelInstanceResult
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.*
import example.riveassets.demo.R // replace with the app's Android namespace

@Composable
fun NativeRating(worker: CommandQueue, rating: MutableState<Float>) {
    val file = ready(rememberRiveFile(RiveFileSource.RawRes.from(R.raw.rating_animation_all), worker)) ?: return
    val board = ready(rememberArtboardResult(file, "Simple")) ?: return
    val machine = ready(rememberStateMachineResult(board, "State Machine 1")) ?: return
    val instance = ready(rememberViewModelInstanceResult(file, ViewModelSource.Named("Rating Animation").defaultInstance())) ?: return
    val latest = rememberUpdatedState(rating)
    var initialized by remember(instance) { mutableStateOf(false) }
    LaunchedEffect(instance) {
        var lastTarget: MutableState<Float>? = null
        var lastValue: Float? = null
        suspend fun reconcile(initial: Boolean = false) {
            while (true) {
                val target = latest.value
                val before = target.value
                if (initial || target !== lastTarget || before != lastValue) {
                    instance.setNumber("Number_Star", before)
                }
                val current = worker.getNumberProperty(instance.instanceHandle, "Number_Star")
                currentCoroutineContext().ensureActive()
                if (latest.value !== target || target.value != before) continue
                lastTarget = target
                lastValue = current
                if (target.value != current) target.value = current
                return
            }
        }
        reconcile(initial = true)
        initialized = true
        merge(
            snapshotFlow { latest.value.let { it to it.value } }.map { Unit },
            instance.getNumberFlow("Number_Star").map { Unit }
        ).conflate().collect { reconcile() }
    }
    if (initialized) Rive(file, artboard = board, stateMachine = machine, viewModelInstance = instance)
}

private fun <T> ready(result: Result<T>): T? = when (result) {
    is Result.Loading -> null
    is Result.Error -> throw result.throwable
    is Result.Success -> result.value
}
```

The native SDK's `remember*` functions manage resource lifetimes. The additional coroutine observes Compose state and the native property, reads after writes through the worker's command queue, checks the current destination, and presents only the initialized instance. The shared `RiveAssetView` handles that synchronization for the generated property key and uses the same native `Rive` composable. This comparison supplies the same caller-owned Worker to both variants; the default needs no explicit Worker.

## Initial values

To use the authored Rive value rather than external application state, import `io.github.alexeymatjuk.riveassets.runtime.RiveBindingInitialSource` and use:

```kotlin
// Jetpack Compose
.bind(RatingAnimationProperties::numberStar, to = rating,
    initialSource = RiveBindingInitialSource.Rive)
```

[Android Advanced](android-advanced.md)
