package io.github.alexeymatjuk.riveassets.runtime

import io.github.alexeymatjuk.riveassets.core.*
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.constrainWidth
import androidx.compose.ui.unit.constrainHeight
import org.junit.Assert.*
import org.junit.Test

class PresentationTest {
    @Test fun localPlaybackOverridesInheritedPauseButNotOptedInReducedMotion() {
        assertTrue(resolveRivePlaying(null, false, false, true))
        assertFalse(resolveRivePlaying(null, true, false, false))
        assertTrue(resolveRivePlaying(true, true, false, true))
        assertFalse(resolveRivePlaying(false, false, false, false))
        assertFalse(resolveRivePlaying(true, true, true, true))
        assertFalse(resolveRivePlaying(null, false, true, true))
        assertTrue(resolveRivePlaying(true, true, true, false))
    }

    @Test fun naturalDimensionsRespectDensityExplicitSizeAndScrollingConstraints() {
        val natural = RiveSize(400.0, 200.0)
        assertEquals(Constraints.fixed(400, 200), naturalRiveConstraints(natural, Density(1f), Constraints()))
        assertEquals(Constraints.fixed(800, 400), naturalRiveConstraints(natural, Density(2f), Constraints()))
        assertEquals(Constraints.fixed(175, 95), naturalRiveConstraints(natural, Density(1f), Constraints.fixed(175, 95)))
        // Vertical scroll leaves height unbounded; horizontal scroll leaves width unbounded.
        assertEquals(Constraints.fixed(300, 200), naturalRiveConstraints(natural, Density(1f), Constraints(maxWidth=300)))
        assertEquals(Constraints.fixed(400, 120), naturalRiveConstraints(natural, Density(1f), Constraints(maxHeight=120)))
        val parent = Constraints(minWidth=100, maxWidth=300, minHeight=40)
        assertEquals(parent, naturalRiveConstraints(RiveSize(0.0, 200.0), Density(1f), parent))
        assertEquals(parent, naturalRiveConstraints(RiveSize(Double.NaN, 200.0), Density(1f), parent))
        val huge = naturalRiveConstraints(RiveSize(1e9, 1e9), Density(1f), parent)
        assertEquals(huge.minWidth, parent.constrainWidth(huge.minWidth))
        assertEquals(huge.minHeight, parent.constrainHeight(huge.minHeight))
        assertEquals(huge.minWidth, huge.maxWidth)
        assertEquals(huge.minHeight, huge.maxHeight)
    }
}
