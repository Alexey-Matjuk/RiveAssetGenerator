package example.riveassets.demo

import androidx.test.ext.junit.runners.AndroidJUnit4
import kotlin.math.abs
import kotlin.math.roundToInt
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class TriggerAndLayoutUiTest {
    @Test
    fun authoredNaturalSizeRespectsParentConstraints() {
        val ui = RiveUiTestHarness()
        ui.run(BindingUiFixtureActivity::class.java, "natural-size", "layout") {
            val bounds = ui.tag("natural-canvas").visibleBounds
            assertTrue("Expected constrained natural width 240 dp: $bounds",
                abs(bounds.width() - (240 * ui.density).roundToInt()) <= 2)
            assertTrue("Expected authored height 200 dp in vertical scroll: $bounds",
                abs(bounds.height() - (200 * ui.density).roundToInt()) <= 2)
            ui.assertStars("natural-canvas", 3)
            val fitted = ui.tag("fitted-canvas").visibleBounds
            assertTrue("Expected fitted width 240 dp: $fitted",
                abs(fitted.width() - (240 * ui.density).roundToInt()) <= 2)
            assertTrue("Expected fitted height 120 dp: $fitted",
                abs(fitted.height() - (120 * ui.density).roundToInt()) <= 2)
            ui.assertStars("fitted-canvas", 3)
        }
    }

    @Test
    fun loadingFailuresAreNonfatalAndReportedOnce() {
        val ui = RiveUiTestHarness()
        ui.run(BindingUiFixtureActivity::class.java, "load-errors", "load-errors") {
            ui.awaitText("Missing file failed: true")
            ui.awaitText("Custom failure UI")
            ui.awaitText("Invalid machine: true / 1 / 1 / 0")
            ui.awaitText("Valid animation ready: true")
            // Subsequent recomposition must not report the same failure again.
            ui.awaitText("Invalid machine: true / 1 / 1 / 0")
        }
    }

    @Test
    fun namedPresetTriggerCallbacksDoNotReplayDisabledEvents() {
        val ui = RiveUiTestHarness()
        ui.run(BindingUiFixtureActivity::class.java, "typed-trigger", "trigger") {
            ui.awaitStation()
            ui.assertTriggerCountsStay(0, 0)
            // First-ever disabled events must never replay on activation.
            ui.tapStation(true); ui.tapStation(false); ui.tapStation(true)
            ui.assertTriggerCountsStay(0, 0)
            ui.tapText("Enable listeners")
            ui.awaitText("Disable listeners")
            ui.assertTriggerCountsStay(0, 0)

            repeat(3) { index ->
                ui.tapStation(true)
                ui.assertTriggerCounts(index + 1, 0)
            }
            ui.tapStation(false)
            ui.assertTriggerCounts(3, 1)
            ui.tapText("Next callback +10")
            ui.awaitText("Next callback +1")
            ui.tapStation(true)
            ui.assertTriggerCounts(13, 1)

            ui.tapText("Disable listeners")
            ui.awaitText("Enable listeners")
            ui.tapStation(true); ui.tapStation(false)
            ui.assertTriggerCountsStay(13, 1)
            ui.tapText("Enable listeners")
            ui.awaitText("Disable listeners")
            ui.assertTriggerCountsStay(13, 1)
            ui.tapStation(true)
            ui.assertTriggerCountsStay(23, 1)
        }
    }
}
