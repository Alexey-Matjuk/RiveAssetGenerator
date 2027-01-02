package io.github.alexeymatjuk.riveassets.runtime

import io.github.alexeymatjuk.riveassets.core.*
import android.util.Log

import androidx.compose.runtime.mutableFloatStateOf
import kotlinx.coroutines.CoroutineStart
import kotlinx.coroutines.cancelAndJoin
import kotlinx.coroutines.flow.MutableSharedFlow
import kotlinx.coroutines.launch
import kotlinx.coroutines.runBlocking
import kotlinx.coroutines.yield
import org.junit.Assert.*
import org.junit.Test

class TriggerListenerTest {
    private class ChestProperties {
        val progress = RiveBindingKey.number("Progress")
        val volume = RiveBindingKey.number("Volume")
        val completed = RiveTriggerKey.trigger("Completed")
        val childDismissed = RiveTriggerKey.trigger("Child/Dismissed")
    }
    private class ChestInstances {
        val closed = RivePreset(RiveViewModelInstance("Closed", 0, true))
    }
    private class ChestViewModels {
        val chest = RiveModel(RiveViewModel("Chest", emptyList(), listOf(RiveViewModelInstance("Closed", 0, true))),
            ChestProperties(), ChestInstances()) { listOf(it.completed, it.childDismissed) }
    }
    private val selection = object : RiveBindablePath<ChestViewModels> {
        override val viewModels = ChestViewModels()
        override val resource = "chest"
        override val artboardName = "Panel"
        override val stateMachineName = "Main"
        override val size = RiveSize(320.0, 540.0)
        override val androidSource = AndroidRiveSource.Asset("chest.riv")
    }

    @Test fun configurationRetainsSelectionSizeAfterBindingsAndTriggers() {
        val initial = selection.viewModel(ChestViewModels::chest)
        val bound = initial.bind(ChestProperties::progress, to = mutableFloatStateOf(0.5f))
        val withTrigger = bound.onTrigger(ChestProperties::completed) { }
        assertEquals(RiveSize(320.0, 540.0), initial.size)
        assertEquals(initial.size, bound.size)
        assertEquals(bound.size, withTrigger.size)
    }

    @Test fun triggerConfigurationsPreserveBindingsAndReplaceOnlyMatchingCallbacks() {
        var count = 0
        val original = selection
            .viewModel(ChestViewModels::chest, instance = ChestInstances::closed)
            .onTrigger(ChestProperties::completed) { count++ }
        assertTrue(original.bindings.isEmpty())
        val unloaded = selection.viewModel(ChestViewModels::chest)
        assertTrue(unloaded.triggers.isEmpty())
        assertEquals(setOf("Completed", "Child/Dismissed"), unloaded.triggerKeys.map { it.path }.toSet())
        assertEquals(unloaded.triggerKeys, original.triggerKeys)
        val combined = original
            .bind(ChestProperties::progress, to=mutableFloatStateOf(0.5f))
            .onTrigger(ChestProperties::childDismissed) { count += 2 }
            .onTrigger(ChestProperties::completed) { count += 10 }
        assertEquals(1, combined.bindings.size)
        assertEquals(listOf("Completed", "Child/Dismissed"), combined.triggers.map { it.property.path })
        combined.triggers.forEach { it.action() }
        assertEquals(12, count)
        assertEquals(1, original.triggers.size) // configuration is immutable
        original.triggers.single().action()
        assertEquals(13, count)
    }

    @Test fun repeatedValueBindingsKeepOnlyTheLatestTargetAndWarnForEachDiscard() {
        Log.warnings.clear()
        val first = mutableFloatStateOf(0.2f)
        val second = mutableFloatStateOf(0.4f)
        val latest = mutableFloatStateOf(0.8f)
        val volume = mutableFloatStateOf(0.6f)
        val original = selection.viewModel(ChestViewModels::chest)
            .bind(ChestProperties::progress, to = first)
        assertTrue(Log.warnings.isEmpty())
        val repeated = original.bind(ChestProperties::progress, to = second)
        val final = repeated.bind(ChestProperties::volume, to = volume)
            .bind(ChestProperties::progress, to = latest, initialSource = RiveBindingInitialSource.Rive)
        assertSame(first, original.bindings.single().target)
        assertSame(second, repeated.bindings.single().target)
        assertEquals(listOf("Progress", "Volume"), final.bindings.map { it.property.path })
        assertSame(latest, final.bindings[0].target)
        assertSame(volume, final.bindings[1].target)
        assertEquals(RiveBindingInitialSource.Rive, final.bindings[0].initialSource)
        val warning = "TypeRive: Duplicate binding for \"Progress\". Previous binding ignored; the last binding wins."
        assertEquals(listOf(warning, warning), Log.warnings)
        Log.warnings.clear()
    }

    @Test fun repeatedUnitEventsHaveNoInitialEmissionAndUseLatestCallbackUntilCancelled() = runBlocking {
        val events = MutableSharedFlow<Unit>()
        var count = 0
        var callback: (() -> Unit)? = null
        val job = launch(start = CoroutineStart.UNDISPATCHED) { collectRiveTriggerEvents(events) { callback } }
        assertEquals(0, count)
        // A previously unassigned handler's events are consumed without replay.
        events.emit(Unit)
        events.emit(Unit)
        yield()
        assertEquals(0, count)
        callback = { count++ }
        events.emit(Unit)
        events.emit(Unit)
        yield()
        assertEquals(2, count)
        callback = { count += 10 }
        events.emit(Unit)
        events.emit(Unit)
        yield()
        assertEquals(22, count)
        callback = null
        events.emit(Unit)
        events.emit(Unit)
        yield()
        assertEquals(22, count)
        callback = { count += 10 }
        yield()
        assertEquals(22, count)
        job.cancelAndJoin()
        events.emit(Unit)
        yield()
        assertEquals(22, count)
        // A new subscription has no replayed events from the disposed one.
        val reentry = launch(start = CoroutineStart.UNDISPATCHED) { collectRiveTriggerEvents(events) { callback } }
        assertEquals(22, count)
        events.emit(Unit)
        yield()
        assertEquals(32, count)
        reentry.cancelAndJoin()
    }
}
