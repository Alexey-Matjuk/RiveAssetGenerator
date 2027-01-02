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

    @Test fun anExplicitAxisPreservesTheAuthoredAspectRatioWithinParentConstraints() {
        val natural = RiveSize(400.0, 200.0)
        val density = Density(1f)
        // A modifier fixes one axis in physical pixels, including in a scroll.
        assertEquals(Constraints.fixed(240, 120), naturalRiveConstraints(natural, density, Constraints(minWidth=240, maxWidth=240)))
        assertEquals(Constraints.fixed(600, 300), naturalRiveConstraints(natural, density, Constraints(minWidth=600, maxWidth=600)))
        assertEquals(Constraints.fixed(180, 90), naturalRiveConstraints(natural, density, Constraints(minHeight=90, maxHeight=90)))
        assertEquals(Constraints.fixed(600, 300), naturalRiveConstraints(natural, Density(2f), Constraints(minHeight=300, maxHeight=300)))
        // A constrained opposite axis and two explicit axes still win over the ratio.
        assertEquals(Constraints.fixed(240, 100), naturalRiveConstraints(natural, density, Constraints(minWidth=240, maxWidth=240, maxHeight=100)))
        assertEquals(Constraints.fixed(160, 90), naturalRiveConstraints(natural, density, Constraints(maxWidth=160, minHeight=90, maxHeight=90)))
        assertEquals(Constraints.fixed(240, 200), naturalRiveConstraints(natural, density, Constraints.fixed(240, 200)))
        assertEquals(Constraints.fixed(0, 0), naturalRiveConstraints(natural, density, Constraints(minWidth=0, maxWidth=0)))
        assertEquals(Constraints.fixed(101, 34), naturalRiveConstraints(RiveSize(3.0, 1.0), Density(2f), Constraints(minWidth=101, maxWidth=101)))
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
