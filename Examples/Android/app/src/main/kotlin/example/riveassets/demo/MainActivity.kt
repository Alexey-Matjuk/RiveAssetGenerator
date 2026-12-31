package example.riveassets.demo

import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.aspectRatio
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.unit.dp
import app.rive.core.CommandQueue
import app.rive.rememberRiveWorker
import kotlin.math.roundToInt
import io.github.alexeymatjuk.riveassets.runtime.RiveAssetView
import rive.generated.RiveAssets
import rive.generated.RiveAssets.RatingAnimationAll.BindingSchemas.RatingAnimationProperties
import rive.generated.RiveAssets.RatingAnimationAll.BindingSchemas.RatingAnimationViewModels
import io.github.alexeymatjuk.riveassets.runtime.viewModel

class MainActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge()
        setContent {
            MaterialTheme {
                // One worker can be reused by multiple independent Rive views.
                val worker = rememberRiveWorker()
                RatingExample(worker)
            }
        }
    }
}

@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun RatingExample(worker: CommandQueue) {
    // This is the source of truth for our Compose controls.
    // Its initial value is sent to Rive before the view is displayed.
    val rating = remember { mutableFloatStateOf(3f) }
    var showIndependentPlayback by remember { mutableStateOf(false) }

    val scene = RiveAssets.RatingAnimationAll.Simple.StateMachine1
    val canvasAspectRatio = (scene.size.width / scene.size.height).toFloat()
    // The generated model and property references are type-checked.
    // The sample's authored default instance is selected automatically.
    val configuration = scene
        .viewModel(RatingAnimationViewModels::ratingAnimation)
        .bind(RatingAnimationProperties::numberStar, to = rating)

    Scaffold { insets ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(insets)
                .verticalScroll(rememberScrollState())
                .semantics { testTagsAsResourceId = true }
                .padding(20.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp)
        ) {
            Text("Rive rating", style = MaterialTheme.typography.headlineMedium)
            Text(
                "Move the native slider, then tap the stars in the animation. " +
                    "Both update the same Compose state."
            )

            Card(modifier = Modifier.fillMaxWidth()) {
                RiveAssetView(
                    configuration,
                    worker,
                    modifier = Modifier.fillMaxWidth().aspectRatio(canvasAspectRatio).testTag("rating-animation"),
                    loading = { Text("Loading animation…", Modifier.padding(16.dp)) },
                    error = { Text("Could not load animation: ${it.message}", Modifier.padding(16.dp)) },
                )
            }

            Text(
                "Rating: ${rating.floatValue.roundToInt()} / 5",
                style = MaterialTheme.typography.titleLarge
            )
            Slider(
                value = rating.floatValue.coerceIn(0f, 5f),
                onValueChange = { rating.floatValue = it.roundToInt().toFloat() },
                valueRange = 0f..5f,
                steps = 4,
                modifier = Modifier.fillMaxWidth().testTag("rating-slider")
            )
            Button(onClick = { rating.floatValue = 3f }) { Text("Reset to 3") }

            TextButton(onClick = { showIndependentPlayback = !showIndependentPlayback }) {
                Text(if (showIndependentPlayback) "Hide independent playback" else "Show independent playback")
            }
            if (showIndependentPlayback) {
                val independentRating = remember { mutableFloatStateOf(2f) }
                Text("Same worker, separate Compose state: tap the second animation independently.")
                Text("Independent rating: ${independentRating.floatValue.roundToInt()} / 5")
                Card(modifier = Modifier.fillMaxWidth()) {
                    RiveAssetView(
                        scene.viewModel(RatingAnimationViewModels::ratingAnimation)
                            .bind(RatingAnimationProperties::numberStar, to = independentRating),
                        worker,
                        modifier = Modifier.fillMaxWidth().aspectRatio(canvasAspectRatio).testTag("independent-animation")
                    )
                }
            }
        }
    }
}
