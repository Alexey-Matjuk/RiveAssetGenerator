package io.github.alexeymatjuk.riveassets.runtime

import io.github.alexeymatjuk.riveassets.core.*
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.rive.Result
import app.rive.core.CommandQueue
import app.rive.core.AudioEngine
import java.util.IdentityHashMap

internal class RiveWorkerLease<W : Any>(
    val worker: W,
    private var relinquish: (() -> Unit)?
) {
    fun close() {
        val close = relinquish ?: return
        relinquish = null
        close()
    }
}

/** Main-thread confined pool: only active scopes own a native worker reference. */
internal class RiveWorkerPool<K : Any, W : Any>(
    private val create: () -> W,
    private val release: (W) -> Unit,
    private val observe: (K, () -> Unit) -> (() -> Unit)
) {
    private class Entry<W : Any>(val worker: W) {
        var users = 1
        var retired = false
        var stopWatching: (() -> Unit)? = null
    }

    private val entries = IdentityHashMap<K, Entry<W>>()

    fun acquire(scope: K): RiveWorkerLease<W> {
        val existing = entries[scope]
        val entry = if (existing != null) {
            existing.users++
            existing
        } else {
            val created = Entry(create())
            entries[scope] = created
            try {
                val stop = observe(scope) { retire(scope, created) }
                if (created.retired) stop() else created.stopWatching = stop
            } catch (failure: Throwable) {
                try {
                    retire(scope, created)
                } finally {
                    release(created.worker)
                }
                throw failure
            }
            created
        }
        return RiveWorkerLease(entry.worker) {
            check(entry.users > 0)
            if (--entry.users == 0) {
                try {
                    retire(scope, entry)
                } finally {
                    release(entry.worker)
                }
            }
        }
    }

    private fun retire(scope: K, entry: Entry<W>) {
        if (entry.retired) return
        entry.retired = true
        if (entries[scope] === entry) entries.remove(scope)
        // On lifecycle destruction the pool forgets the scope immediately.
        // Live compositions still own their leases until their own disposal.
        val stop = entry.stopWatching
        entry.stopWatching = null
        stop?.invoke()
    }
}

/** Match the SDK's RESUMED audio ownership, idempotently even on initial registration. */
internal fun watchRiveWorkerLifecycle(
    lifecycle: Lifecycle,
    startAudio: () -> Unit,
    stopAudio: () -> Unit,
    retire: () -> Unit
): () -> Unit {
    var audioAcquired = false
    var closed = false
    fun resume() {
        if (!closed && !audioAcquired) {
            startAudio()
            audioAcquired = true
        }
    }
    fun pause() {
        if (audioAcquired) {
            audioAcquired = false
            stopAudio()
        }
    }
    var registered = false
    val observer = LifecycleEventObserver { _, event ->
        try {
            when (event) {
                Lifecycle.Event.ON_RESUME -> resume()
                Lifecycle.Event.ON_PAUSE -> pause()
                Lifecycle.Event.ON_DESTROY -> {
                    try { pause() } finally { retire() }
                }
                else -> Unit
            }
        } catch (failure: Exception) {
            if (!registered) throw failure // Initial setup is reported as a load failure by the view.
            logRiveDiagnostic(failure)
        }
    }
    fun close() {
        if (closed) return
        closed = true
        try { lifecycle.removeObserver(observer) } finally { pause() }
    }
    try {
        lifecycle.addObserver(observer)
        // LifecycleRegistry can already deliver ON_RESUME on addObserver.
        // Rechecking is safe because resume() is independently idempotent.
        if (lifecycle.currentState.isAtLeast(Lifecycle.State.RESUMED)) resume()
        registered = true
    } catch (failure: Throwable) {
        close()
        throw failure
    }
    return ::close
}

private val sharedRiveWorkers = RiveWorkerPool<Lifecycle, CommandQueue>(
    create = { CommandQueue() },
    release = { it.release("RiveAssetView", "Last shared view disposed") },
    observe = { lifecycle, retire ->
        watchRiveWorkerLifecycle(lifecycle, AudioEngine::acquire, AudioEngine::release, retire)
    }
)

@Composable
internal fun WithAssetWorker(
    supplied: CommandQueue?,
    loading: @Composable () -> Unit,
    error: @Composable (Throwable) -> Unit,
    content: @Composable (CommandQueue) -> Unit
) {
    // A caller-provided worker is borrowed: its creator manages audio and ownership.
    if (supplied != null) {
        key(supplied) { content(supplied) }
        return
    }
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    key(lifecycle) {
        var result by remember { mutableStateOf<Result<CommandQueue>>(Result.Loading) }
        // Acquire only after a successful composition, not in remember.
        DisposableEffect(lifecycle) {
            var lease: RiveWorkerLease<CommandQueue>? = null
            if (lifecycle.currentState != Lifecycle.State.DESTROYED) {
                try {
                    lease = sharedRiveWorkers.acquire(lifecycle)
                    result = Result.Success(lease.worker)
                } catch (failure: Exception) {
                    result = Result.Error(failure)
                }
            }
            onDispose {
                try { lease?.close() }
                catch (failure: Exception) { logRiveDiagnostic(failure) }
            }
        }
        when (val resolved = result) {
            is Result.Loading -> loading()
            is Result.Error -> error(resolved.throwable)
            is Result.Success -> content(resolved.value)
        }
    }
}
