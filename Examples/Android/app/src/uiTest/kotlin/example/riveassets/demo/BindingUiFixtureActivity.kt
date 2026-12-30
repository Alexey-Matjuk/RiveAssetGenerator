package example.riveassets.demo

import android.os.Bundle
import android.util.Log
import app.rive.Rive
import app.rive.RiveFileSource
import app.rive.Result
import app.rive.ViewModelSource
import app.rive.rememberRiveWorker
import app.rive.rememberRiveFile
import app.rive.rememberArtboardResult
import app.rive.rememberStateMachineResult
import app.rive.rememberViewModelInstanceResult
import androidx.compose.runtime.LaunchedEffect
import androidx.activity.ComponentActivity
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.ExperimentalComposeUiApi
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.unit.dp
import io.github.alexeymatjuk.riveassets.runtime.RiveAssetView
import io.github.alexeymatjuk.riveassets.runtime.viewModel
import rive.generated.RiveAssets
import rive.generated.RiveAssets.FontDbStationSign.BindingSchemas.StationSignInstances
import rive.generated.RiveAssets.FontDbStationSign.BindingSchemas.StationSignProperties
import rive.generated.RiveAssets.FontDbStationSign.BindingSchemas.StationSignViewModels
import rive.generated.RiveAssets.RatingAnimationAll.BindingSchemas.RatingAnimationProperties
import rive.generated.RiveAssets.RatingAnimationAll.BindingSchemas.RatingAnimationViewModels

/** An instrumentation-only entry point; not present in the normal example APK. */
class BindingUiFixtureActivity : ComponentActivity() {
    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        val fixture = intent.getStringExtra("fixture")
        setContent {
            MaterialTheme {
                when (fixture) {
                    "layout" -> NaturalSizeFixture()
                    "native" -> NativeRatingFixture()
                    else -> TriggerFixture()
                }
            }
        }
    }
}

@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun NaturalSizeFixture() {
    val rating = remember { mutableFloatStateOf(3f) }
    val configuration = RiveAssets.RatingAnimationAll.Simple.StateMachine1
        .viewModel(RatingAnimationViewModels::ratingAnimation)
        .bind(RatingAnimationProperties::numberStar, to = rating)
    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState())
            .semantics { testTagsAsResourceId = true }.padding(12.dp)
    ) {
        Text("Natural canvas")
        // No size or worker passed: parent width is 240 dp, authored height 200 dp.
        Box(Modifier.width(240.dp)) {
            RiveAssetView(configuration, modifier = Modifier.testTag("natural-canvas"))
        }
    }
}

@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun TriggerFixture() {
    var enabled by remember { mutableStateOf(false) }
    var increment by remember { mutableIntStateOf(1) }
    var next by remember { mutableIntStateOf(0) }
    var previous by remember { mutableIntStateOf(0) }
    var replaced by remember { mutableIntStateOf(0) }
    val step = increment
    val base = RiveAssets.FontDbStationSign.StationSign.StateMachine1
        .viewModel(StationSignViewModels::stationSign, instance = StationSignInstances::shibuya)
    val configuration = if (enabled) base
        .onTrigger(StationSignProperties::next) { replaced++ }
        .onTrigger(StationSignProperties::next) { next += step }
        .onTrigger(StationSignProperties::previous) { previous++ }
    else base

    Column(
        Modifier.fillMaxSize().verticalScroll(rememberScrollState())
            .semantics { testTagsAsResourceId = true }.padding(12.dp)
    ) {
        Text("Typed station triggers", style = MaterialTheme.typography.titleLarge)
        Text("Next: $next Previous: $previous Replaced: $replaced")
        Row {
            TextButton(onClick = { increment = if (increment == 1) 10 else 1 }) {
                Text(if (increment == 1) "Next callback +10" else "Next callback +1")
            }
            TextButton(onClick = { enabled = !enabled }) {
                Text(if (enabled) "Disable listeners" else "Enable listeners")
            }
        }
        // The letterboxed 360 × 640 artboard preserves its authored hit regions.
        // Use fixed bounds across the test; resizing a settled scene is an
        // independently reproduced native SDK/emulator graphics limitation.
        RiveAssetView(
            configuration,
            modifier = Modifier.fillMaxWidth().height(500.dp).testTag("station-canvas"),
            loading = { Text("Loading station") },
            error = { Text("Station error: ${it.message}") }
        )
    }
}

/** Diagnostic comparator: only the official SDK, without generated adapters. */
@OptIn(ExperimentalComposeUiApi::class)
@Composable
private fun NativeRatingFixture() {
    val worker = rememberRiveWorker()
    val file = readyNative(rememberRiveFile(RiveFileSource.RawRes.from(R.raw.rating_animation_all), worker)) ?: return
    val board = readyNative(rememberArtboardResult(file, "Simple")) ?: return
    val machine = readyNative(rememberStateMachineResult(board, "State Machine 1")) ?: return
    val instance = readyNative(rememberViewModelInstanceResult(file,
        ViewModelSource.Named("Rating Animation").defaultInstance())) ?: return
    var initialized by remember(instance) { mutableStateOf(false) }
    LaunchedEffect(instance) {
        instance.setNumber("Number_Star", 3f)
        val value = worker.getNumberProperty(instance.instanceHandle, "Number_Star")
        check(value == 3f) { "Stock SDK readback after writing Number_Star=3 was $value" }
        Log.i("RiveUiTest", "Stock SDK Number_Star readback=3")
        initialized = true
    }
    if (initialized) Column(
        Modifier.fillMaxSize().semantics { testTagsAsResourceId = true }.padding(12.dp)
    ) {
        Text("Native SDK rating comparator")
        Box(Modifier.width(240.dp).height(200.dp).testTag("native-canvas")) {
            Rive(file, artboard = board, stateMachine = machine, viewModelInstance = instance,
                modifier = Modifier.fillMaxSize())
        }
    }
}

private fun <T> readyNative(result: Result<T>): T? = when (result) {
    is Result.Loading -> null
    is Result.Error -> throw result.throwable
    is Result.Success -> result.value
}
