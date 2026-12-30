package io.github.alexeymatjuk.riveassets.runtime

import io.github.alexeymatjuk.riveassets.core.*
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.MutableState
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.launch
import kotlinx.coroutines.yield
import kotlinx.coroutines.CompletableDeferred
import org.junit.Test
import org.junit.Assert.assertEquals

class BindingSyncTest {
    @Test fun initialBindingWinsAndNativeInvalidationReadsCurrentRatherThanReplayingEcho() = runBlocking {
        val state = mutableFloatStateOf(0.5f)
        var native = 0f
        val sync = RiveValueSynchronizer({ state }, { native = it }, { native })
        sync.reconcile(RiveBindingInitialSource.Binding)
        assertEquals(0.5f, native, 0f)
        state.floatValue = 0.2f
        sync.reconcile()
        state.floatValue = 0.8f
        sync.reconcile()
        sync.reconcile() // delayed notification for 0.2 reads the current value, not the old payload
        assertEquals(0.8f, state.floatValue, 0f)
        native = 0.9f
        sync.reconcile()
        assertEquals(0.9f, state.floatValue, 0f)
    }
    @Test fun targetReplacementWhileReadingNeverWritesOldDestination() = runBlocking {
        val old = mutableFloatStateOf(0f)
        val new = mutableFloatStateOf(0f)
        var target: MutableState<Float> = old
        var native = 0.25f
        var first = true
        val sync = RiveValueSynchronizer({ target }, { native = it }, {
            if (first) { first = false; target = new }
            native
        })
        sync.reconcile(RiveBindingInitialSource.Rive)
        assertEquals(0f, old.floatValue, 0f)
        assertEquals(0.25f, new.floatValue, 0f)
    }
    @Test fun sliderEditDuringReadAndCancellationAreRespected() = runBlocking {
        val state = mutableFloatStateOf(0.5f)
        var native = 0f
        var first = true
        val sync = RiveValueSynchronizer({ state }, { native = it }, {
            if (first) { first = false; state.floatValue = 0.75f }
            native
        })
        sync.reconcile(RiveBindingInitialSource.Binding)
        assertEquals(0.75f, native, 0f)
        val blocked = CompletableDeferred<Unit>()
        val cancelled = RiveValueSynchronizer({ state }, { native = it }, { blocked.await(); 1f })
        val job = launch { cancelled.reconcile(RiveBindingInitialSource.Rive) }
        yield()
        job.cancel()
        blocked.complete(Unit)
        job.join()
        assertEquals(0.75f, state.floatValue, 0f)
    }
}
