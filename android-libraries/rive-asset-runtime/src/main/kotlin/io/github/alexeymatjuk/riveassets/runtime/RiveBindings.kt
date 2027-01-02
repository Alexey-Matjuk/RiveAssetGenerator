package io.github.alexeymatjuk.riveassets.runtime

import io.github.alexeymatjuk.riveassets.core.*
import android.graphics.Color
import android.util.Log
import androidx.compose.runtime.Composable
import androidx.compose.runtime.SideEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.MutableState
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberUpdatedState
import androidx.compose.runtime.setValue
import androidx.compose.runtime.snapshotFlow
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import app.rive.Artboard
import app.rive.Result
import app.rive.RiveFile
import app.rive.StateMachine
import app.rive.ViewModelInstance
import app.rive.ViewModelInstanceSource
import app.rive.ViewModelSource
import app.rive.rememberViewModelInstanceResult
import app.rive.core.CommandQueue
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.collect
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.flow.map
import kotlinx.coroutines.flow.merge
import kotlin.reflect.KProperty1

/** Each generated selection exposes only its owning artboard's model schema. */
interface RiveBindablePath<M> : AndroidRivePath {
    val viewModels: M
}

enum class RiveBindingInitialSource { Binding, Rive }

/** The native SDK mapping for a descriptor's closed, typed scalar family. */
private class NativeProperty<T : Any>(
    val set: (ViewModelInstance, T) -> Unit,
    val read: suspend (ViewModelInstance, CommandQueue) -> T,
    val changes: (ViewModelInstance) -> Flow<T>
)

// Every subtype fixes T at construction in the sealed core descriptor family.
// The erased cast is confined to this mapping, never used for caller values.
@Suppress("UNCHECKED_CAST")
private fun <T : Any> RiveBindingKey<T>.nativeProperty(): NativeProperty<T> = when (this) {
    is RiveBindingKey.Number -> NativeProperty<Float>(
        { i, v -> i.setNumber(path, v) }, { i, w -> w.getNumberProperty(i.instanceHandle, path) }, { i -> i.getNumberFlow(path) })
    is RiveBindingKey.Text -> NativeProperty<String>(
        { i, v -> i.setString(path, v) }, { i, w -> w.getStringProperty(i.instanceHandle, path) }, { i -> i.getStringFlow(path) })
    is RiveBindingKey.BooleanValue -> NativeProperty<Boolean>(
        { i, v -> i.setBoolean(path, v) }, { i, w -> w.getBooleanProperty(i.instanceHandle, path) }, { i -> i.getBooleanFlow(path) })
    is RiveBindingKey.Color -> NativeProperty<Int>(
        { i, v -> i.setColor(path, v) }, { i, w -> w.getColorProperty(i.instanceHandle, path) }, { i -> i.getColorFlow(path) })
    is RiveBindingKey.Enumeration<T> -> NativeProperty<T>(
        { i, v -> i.setEnum(path, encode(v)) }, { i, w -> decode(w.getEnumProperty(i.instanceHandle, path)) }, { i -> i.getEnumFlow(path).map(decode) })
} as NativeProperty<T>

/** A single immutable selection, preset and list of bindings. */
class RiveConfiguration<P> internal constructor(
    internal val path: AndroidRivePath,
    internal val source: ViewModelInstanceSource,
    private val properties: P,
    internal val triggerKeys: List<RiveTriggerKey>,
    internal val bindings: List<RiveBinding<*>> = emptyList(),
    internal val triggers: List<RiveTriggerBinding> = emptyList()
) {
    /** Authored dimensions of the selected artboard, available before loading Rive. */
    val size: RiveSize get() = path.size

    /** One binding per property; a repeated declaration warns and replaces the previous binding. */
    fun <T : Any> bind(
        property: KProperty1<P, RiveBindingKey<T>>,
        to: MutableState<T>,
        initialSource: RiveBindingInitialSource = RiveBindingInitialSource.Binding
    ): RiveConfiguration<P> {
        val key = property.get(properties)
        val binding = RiveBinding(key, to, initialSource)
        val updated = if (bindings.none { it.property.path == key.path }) bindings + binding
        else {
            Log.w("TypeRive", "Duplicate binding for \"${key.path}\". Previous binding ignored; the last binding wins.")
            bindings.map { if (it.property.path == key.path) binding else it }
        }
        return RiveConfiguration(path, source, properties, triggerKeys, updated, triggers)
    }

    /** Observe a native trigger firing. The latest callback for a path replaces the earlier one. */
    fun onTrigger(
        property: KProperty1<P, RiveTriggerKey>,
        action: () -> Unit
    ): RiveConfiguration<P> {
        val key = property.get(properties)
        val listener = RiveTriggerBinding(key, action)
        val updated = if (triggers.none { it.property.path == key.path }) triggers + listener
            else triggers.map { if (it.property.path == key.path) listener else it }
        return RiveConfiguration(path, source, properties, triggerKeys, bindings, updated)
    }
}

fun <M, P, I> RiveBindablePath<M>.viewModel(
    model: KProperty1<M, RiveModel<P, I>>,
    instance: KProperty1<I, RivePreset>? = null
): RiveConfiguration<P> {
    val selected = model.get(viewModels)
    val source = ViewModelSource.Named(selected.name)
    val preset = instance?.get(selected.instances)
    val instanceSource = when {
        preset != null -> source.namedInstance(preset.name)
        selected.hasDefault -> source.defaultInstance()
        else -> source.blankInstance()
    }
    return RiveConfiguration(this, instanceSource, selected.properties, selected.triggerKeys)
}

/** One serialized stream merger per property. A native notification is an invalidation,
 * not a value to replay: a fresh SDK read is a command-queue barrier after any write. */
internal class RiveValueSynchronizer<T : Any>(
    private val currentTarget: () -> MutableState<T>,
    private val set: (T) -> Unit,
    private val read: suspend () -> T
) {
    private var lastTarget: MutableState<T>? = null
    private var lastValue: T? = null

    suspend fun reconcile(initialSource: RiveBindingInitialSource? = null) {
        while (true) {
            val destination = currentTarget()
            val before = destination.value
            val external = initialSource == RiveBindingInitialSource.Binding ||
                (initialSource != RiveBindingInitialSource.Rive &&
                    (lastTarget !== destination || lastValue != before))
            if (external) set(before)
            val confirmed = read()
            currentCoroutineContext().ensureActive()
            // A new target or a slider edit while the SDK is reading takes priority;
            // do not ever write the result to an invalidated destination.
            if (currentTarget() !== destination || destination.value != before) continue
            lastTarget = destination
            lastValue = confirmed
            if (before != confirmed) destination.value = confirmed
            return
        }
    }
}

/** Remembers only the native instance + synchronization lifetime, never an independent player. */
internal class RiveBinding<T : Any>(
    val property: RiveBindingKey<T>,
    val target: MutableState<T>,
    val initialSource: RiveBindingInitialSource
) {
    @Composable
    fun connect(instance: ViewModelInstance, worker: CommandQueue): Result<Unit> {
        // The latest destination, including a same-value replacement MutableState, is
        // read after every suspension. A state edit never changes mount identity.
        val latest = rememberUpdatedState(this)
        val native = remember(property) { property.nativeProperty() }
        var status by remember(instance, property.path, initialSource) {
            mutableStateOf<Result<Unit>>(Result.Loading)
        }
        LaunchedEffect(instance, property.path, initialSource) {
            try {
                val synchronizer = RiveValueSynchronizer(
                    { latest.value.target },
                    { native.set(instance, it) },
                    { native.read(instance, worker) }
                )
                synchronizer.reconcile(initialSource)
                // All initial native values are confirmed before Rive is presented.
                status = Result.Success(Unit)
                merge(
                    snapshotFlow { latest.value.target.let { it to it.value } }.map { Unit },
                    native.changes(instance).map { Unit }
                ).conflate().collect { synchronizer.reconcile() }
            } catch (cancelled: CancellationException) {
                throw cancelled
            } catch (failure: Exception) {
                status = Result.Error(failure)
            }
        }
        return status
    }
}

internal data class RiveBindingPresentation(val state: RiveAssetLoadState, val diagnostics: List<Throwable> = emptyList())

internal fun bindingPresentation(hasPresented: Boolean, statuses: List<Result<Unit>>): RiveBindingPresentation {
    val failures = statuses.filterIsInstance<Result.Error>().map { it.throwable }
    return when {
        hasPresented -> RiveBindingPresentation(RiveAssetLoadState.Ready, failures)
        failures.isNotEmpty() -> RiveBindingPresentation(RiveAssetLoadState.Failed(failures.first()))
        statuses.any { it is Result.Loading } -> RiveBindingPresentation(RiveAssetLoadState.Loading)
        else -> RiveBindingPresentation(RiveAssetLoadState.Ready)
    }
}

@Composable
internal fun RenderBoundRive(
    file: RiveFile, board: Artboard, machine: StateMachine, configuration: RiveConfiguration<*>,
    worker: CommandQueue, presentation: RivePresentation,
    feedback: RiveRenderFeedback
) {
    when (val result = rememberViewModelInstanceResult(file, configuration.source)) {
        is Result.Loading -> feedback.Loading()
        is Result.Error -> feedback.Failed(result.throwable)
        is Result.Success -> key(result.value) {
            val instance = result.value
            val statuses = configuration.bindings.map { binding ->
                // Property selection and startup authority participate in the effect
                // identity, but slider values and destinations never do.
                key(binding.property.path, binding.initialSource) { binding.connect(instance, worker) }
            }
            // Observe every finite authored trigger in the selected schema before
            // playback. Native unsubscribe/re-subscribe can replay a fired flag.
            val triggerStatuses = configuration.triggerKeys.map { property ->
                val action = configuration.triggers.firstOrNull { it.property.path == property.path }?.action
                key("trigger", property.path) { connectRiveTrigger(instance, property, action) }
            }
            var hasPresented by remember(instance) { mutableStateOf(false) }
            val result = bindingPresentation(hasPresented, statuses + triggerStatuses)
            when (val state = result.state) {
                RiveAssetLoadState.Loading -> feedback.Loading()
                is RiveAssetLoadState.Failed -> feedback.Failed(state.error)
                RiveAssetLoadState.Ready -> {
                    // After initial preparation, binding/trigger failures are diagnostics.
                    // Keep the existing renderer and unaffected channels alive.
                    if (!hasPresented) SideEffect { hasPresented = true }
                    feedback.Ready(result.diagnostics)
                    RenderNativeRive(file, presentation, board, machine, instance)
                }
            }
        }
    }
}
