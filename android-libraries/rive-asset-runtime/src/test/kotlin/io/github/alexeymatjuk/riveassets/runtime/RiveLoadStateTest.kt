package io.github.alexeymatjuk.riveassets.runtime

import android.util.Log
import app.rive.Result
import org.junit.Assert.*
import org.junit.Test

class RiveLoadStateTest {
    @Test fun preparationReportsLoadingAndFailureOnceWithoutThrowing() {
        Log.errors.clear()
        val states = mutableListOf<RiveAssetLoadState>()
        val error = IllegalStateException("missing artboard")
        val observer = RiveLoadObserver()
        repeat(2) { observer.update(RiveAssetLoadState.Loading, emptyList(), states::add, ::logRiveFailure, ::logRiveDiagnostic) }
        repeat(3) { observer.update(RiveAssetLoadState.Failed(error), emptyList(), states::add, ::logRiveFailure, ::logRiveDiagnostic) }
        assertEquals(listOf(RiveAssetLoadState.Loading, RiveAssetLoadState.Failed(error)), states)
        assertEquals(listOf("TypeRive: Could not prepare Rive: missing artboard"), Log.errors)
        Log.errors.clear()
    }

    @Test fun readinessAndLateDiagnosticsAreSeparateEvents() {
        Log.errors.clear()
        val states = mutableListOf<RiveAssetLoadState>()
        val observer = RiveLoadObserver()
        val first = IllegalStateException("binding read failed")
        val second = IllegalStateException("trigger subscription failed")
        // A ready resource can be available immediately, but loading/ready are reported once.
        observer.update(RiveAssetLoadState.Ready, emptyList(), states::add, ::logRiveFailure, ::logRiveDiagnostic)
        repeat(2) { observer.update(RiveAssetLoadState.Ready, listOf(first), states::add, ::logRiveFailure, ::logRiveDiagnostic) }
        observer.update(RiveAssetLoadState.Ready, listOf(first, second), states::add, ::logRiveFailure, ::logRiveDiagnostic)
        assertEquals(listOf(RiveAssetLoadState.Loading, RiveAssetLoadState.Ready), states)
        assertEquals(listOf("TypeRive: Rive diagnostic: binding read failed", "TypeRive: Rive diagnostic: trigger subscription failed"), Log.errors)
        Log.errors.clear()
    }

    @Test fun failedInitialBindingPreventsReadinessButLateFailureKeepsRendererReady() {
        val error = IllegalStateException("binding failed")
        val statuses = listOf(Result.Success(Unit), Result.Error(error))
        assertEquals(RiveAssetLoadState.Failed(error), bindingPresentation(false, statuses).state)
        assertEquals(RiveAssetLoadState.Loading, bindingPresentation(false, listOf(Result.Success(Unit), Result.Loading)).state)
        assertEquals(RiveAssetLoadState.Ready, bindingPresentation(false, listOf(Result.Success(Unit))).state)
        val late = bindingPresentation(true, statuses)
        assertEquals(RiveAssetLoadState.Ready, late.state)
        assertEquals(listOf(error), late.diagnostics)
        assertEquals(RiveAssetLoadState.Ready, bindingPresentation(true, listOf(Result.Loading)).state)
    }
}
