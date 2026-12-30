package example.riveassets.demo

import androidx.test.ext.junit.runners.AndroidJUnit4
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class RatingBindingUiTest {
    @Test
    fun initialAndTwoWayBindingAndIndependentPlayback() {
        val ui = RiveUiTestHarness()
        ui.run(MainActivity::class.java, "rating-binding") {
            ui.awaitText("Rating: 3 / 5")
            ui.visibleCanvas("rating-animation", 2f)
            ui.assertStars("rating-animation", 3)
            ui.assertSlider(3)

            // Native slider -> actual Rive pixels.
            ui.tapSlider(5)
            ui.awaitText("Rating: 5 / 5")
            ui.assertStars("rating-animation", 5)
            ui.assertSlider(5)

            // Authored Rive pointer -> app state + native slider (its subsequent
            // reset/set changes are verified visually).
            ui.tapStar("rating-animation", 1)
            ui.awaitText("Rating: 1 / 5")
            ui.assertStars("rating-animation", 1)
            ui.assertSlider(1)
            ui.tapText("Reset to 3")
            ui.awaitText("Rating: 3 / 5")
            ui.assertStars("rating-animation", 3)

            // Different instances share a worker but must never share state.
            ui.tapText("Show independent playback")
            ui.awaitText("Independent rating: 2 / 5")
            ui.visibleCanvas("independent-animation", 2f)
            ui.assertStars("independent-animation", 2)
            ui.tapStar("independent-animation", 5)
            ui.awaitText("Independent rating: 5 / 5")
            ui.assertStars("independent-animation", 5)

            // Return to the primary controls if a small viewport scrolled down.
            ui.visibleCanvas("rating-animation", 2f, towardTop = true)
            ui.awaitText("Rating: 3 / 5")
            ui.assertStars("rating-animation", 3)
            ui.tapSlider(4)
            ui.awaitText("Rating: 4 / 5")
            ui.assertStars("rating-animation", 4)
            ui.assertSlider(4)
            ui.visibleCanvas("independent-animation", 2f)
            ui.awaitText("Independent rating: 5 / 5")
            ui.assertStars("independent-animation", 5)
        }
    }
}
