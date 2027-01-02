package io.github.alexeymatjuk.riveassets.runtime

import android.util.Log
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect

/** Preparation state, not a first-frame rendering guarantee. */
sealed interface RiveAssetLoadState {
    data object Loading : RiveAssetLoadState
    data object Ready : RiveAssetLoadState
    data class Failed(val error: Throwable) : RiveAssetLoadState
}

internal fun logRiveFailure(error: Throwable) {
    Log.e("TypeRive", "Could not prepare Rive", error)
}

internal fun logRiveDiagnostic(error: Throwable) {
    Log.e("TypeRive", "Rive diagnostic", error)
}

/** One observer per mount, with no Compose state mutation during composition. */
internal class RiveLoadObserver {
    private var last: RiveAssetLoadState? = null
    private var diagnostics: List<Throwable> = emptyList()

    fun update(state: RiveAssetLoadState, failures: List<Throwable>,
               onState: (RiveAssetLoadState) -> Unit, onFailure: (Throwable) -> Unit,
               onDiagnostic: (Throwable) -> Unit) {
        if (last == null && state != RiveAssetLoadState.Loading) {
            // A cached resource can be ready during the first committed composition.
            last = RiveAssetLoadState.Loading
            onState(RiveAssetLoadState.Loading)
        }
        if (state != last) {
            last = state
            onState(state)
            if (state is RiveAssetLoadState.Failed) onFailure(state.error)
        }
        val previous = diagnostics
        diagnostics = failures.distinct()
        diagnostics.filter { error -> previous.none { it === error } }.forEach(onDiagnostic)
    }
}

/** UI slots remain native composables; events are delivered after successful composition. */
internal class RiveRenderFeedback(
    private val observer: RiveLoadObserver,
    private val loading: @Composable () -> Unit,
    private val error: @Composable (Throwable) -> Unit,
    private val onState: (RiveAssetLoadState) -> Unit,
    private val onFailure: (Throwable) -> Unit,
    private val onDiagnostic: (Throwable) -> Unit
) {
    @Composable fun Loading() {
        Report(RiveAssetLoadState.Loading)
        loading()
    }

    @Composable fun Failed(failure: Throwable) {
        Report(RiveAssetLoadState.Failed(failure))
        error(failure)
    }

    @Composable fun Ready(diagnostics: List<Throwable> = emptyList()) {
        Report(RiveAssetLoadState.Ready, diagnostics)
    }

    @Composable private fun Report(state: RiveAssetLoadState, diagnostics: List<Throwable> = emptyList()) {
        SideEffect { observer.update(state, diagnostics, onState, onFailure, onDiagnostic) }
    }
}
