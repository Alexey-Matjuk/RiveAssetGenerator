package io.github.alexeymatjuk.riveassets.runtime

import io.github.alexeymatjuk.riveassets.core.*
import android.util.Log

import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleOwner
import androidx.lifecycle.LifecycleRegistry
import org.junit.Assert.*
import org.junit.Test

class SharedWorkerPoolTest {
    private class Owner : LifecycleOwner {
        override val lifecycle = LifecycleRegistry.createUnsafe(this)
        fun resume() {
            lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_CREATE)
            lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_START)
            lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_RESUME)
        }
    }
    private class Worker

    @Test fun sharedViewsReleaseOnlyTheirOwnLeaseAndAudioScope() {
        var audioReferences = 1 // Another SDK-owned worker has its own active audio reference.
        val released = mutableListOf<Worker>()
        val pool = RiveWorkerPool<Lifecycle, Worker>({ Worker() }, { released.add(it) }) { lifecycle, retire ->
            watchRiveWorkerLifecycle(lifecycle, { audioReferences++ }, { audioReferences-- }, retire)
        }
        val owner = Owner().also { it.resume() }
        val first = pool.acquire(owner.lifecycle)
        val second = pool.acquire(owner.lifecycle)
        assertSame(first.worker, second.worker)
        assertEquals(2, audioReferences) // Registering in RESUMED must not double-acquire.
        first.close()
        first.close()
        assertTrue(released.isEmpty())
        assertEquals(2, audioReferences)
        owner.lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_PAUSE)
        assertEquals(1, audioReferences)
        owner.lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_RESUME)
        assertEquals(2, audioReferences)
        second.close()
        assertEquals(listOf(first.worker), released)
        assertEquals(1, audioReferences)
        // Reentry creates a fresh native worker; the stale lease cannot affect it.
        val reentered = pool.acquire(owner.lifecycle)
        assertNotSame(first.worker, reentered.worker)
        first.close()
        assertEquals(1, released.size)
        val otherOwner = Owner().also { it.resume() }
        val independent = pool.acquire(otherOwner.lifecycle)
        assertNotSame(reentered.worker, independent.worker)
        assertEquals(3, audioReferences)
        owner.lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_DESTROY)
        assertEquals(2, audioReferences)
        assertEquals(1, released.size) // The surviving mounted lease still owns the worker.
        reentered.close()
        independent.close()
        assertEquals(3, released.size)
        assertEquals(1, audioReferences) // The external SDK worker is untouched.
    }

    @Test fun laterAudioLifecycleFailureIsNonfatal() {
        Log.errors.clear()
        val owner = Owner().also { it.resume() }
        var starts = 0
        var retires = 0
        val close = watchRiveWorkerLifecycle(owner.lifecycle, {
            if (++starts == 2) error("audio unavailable")
        }, {}, { retires++ })
        owner.lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_PAUSE)
        owner.lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_RESUME)
        assertEquals(listOf("TypeRive: Rive diagnostic: audio unavailable"), Log.errors)
        owner.lifecycle.handleLifecycleEvent(Lifecycle.Event.ON_DESTROY)
        assertEquals(1, retires)
        close()
        Log.errors.clear()
    }

    @Test fun creationAndObserverFailureDoNotLeaveStaleEntries() {
        var failCreate = true
        var failObserve = true
        val released = mutableListOf<Worker>()
        val pool = RiveWorkerPool<Any, Worker>(
            { if (failCreate) { failCreate = false; error("create failed") }; Worker() },
            { released.add(it) }
        ) { _, _ ->
            if (failObserve) { failObserve = false; error("observe failed") }
            ({})
        }
        val scope = Any()
        assertThrows(IllegalStateException::class.java) { pool.acquire(scope) }
        assertTrue(released.isEmpty())
        assertThrows(IllegalStateException::class.java) { pool.acquire(scope) }
        assertEquals(1, released.size)
        val lease = pool.acquire(scope)
        assertNotSame(released.single(), lease.worker)
        lease.close()
        assertEquals(2, released.size)
    }
}
