package io.github.alexeymatjuk.riveassets.core

import org.junit.Assert.*
import org.junit.Test

class RiveCoreTest {
    @Test fun sharedMetadataAndSelectionSizingAreOwnerScoped() {
        val first = RiveArtboard("Panel", 400.0, 200.0, null, emptyList(), listOf(RiveStateMachine("Main")))
        val second = RiveArtboard("Other", 640.0, 360.0, null, emptyList(), listOf(RiveStateMachine("Main")))
        val file = object : RiveAsset {
            override val resource = "opening_panel"
            override val identifier = "openingPanel"
            override val metadata = RiveMetadata(7, 5, listOf(first, second), emptyList(), emptyList())
        }
        val board = object : RiveArtboardPath {
            override val asset = file
            override val metadata = second
        }
        val machine = object : RiveStateMachinePath {
            override val artboard = board
            override val metadata = second.stateMachines.single()
        }
        assertEquals(RiveSize(400.0, 200.0), file.size)
        assertEquals(RiveSize(640.0, 360.0), board.size)
        assertEquals(board.size, machine.size)
        assertEquals("Other", machine.artboardName)
        assertEquals("Main", machine.stateMachineName)
        assertEquals(file.resource, machine.resource)
        assertSame(file, machine.asset)
        assertSame(second, board.metadata)
        assertSame(second.stateMachines.single(), machine.metadata)
        assertNull(file.artboardName)
        assertNull(board.stateMachineName)
    }

    @Test fun scalarAndTriggerKeysHaveDistinctTypesAndNativePaths() {
        val number: RiveBindingKey<Float> = RiveBindingKey.number("Child/Progress")
        val trigger: RiveTriggerKey = RiveTriggerKey.trigger("Child/Completed")
        assertEquals("Child/Progress", number.path)
        assertEquals("Child/Completed", trigger.path)
        assertTrue(number is RiveBindingKey.Number)
    }
}
