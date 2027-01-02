package example.riveassets.demo

import android.os.Bundle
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
import io.github.alexeymatjuk.riveassets.core.RiveSize
import io.github.alexeymatjuk.riveassets.runtime.AndroidRivePath
import io.github.alexeymatjuk.riveassets.runtime.AndroidRiveSource
import io.github.alexeymatjuk.riveassets.runtime.RiveAssetLoadState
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
                    "load-errors" -> LoadErrorFixture()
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
        Text("Fitted canvas")
        Box(Modifier.width(240.dp)) {
            RiveAssetView(
                RiveAssets.RatingAnimationAll.Simple.StateMachine1
                    .viewModel(RatingAnimationViewModels::ratingAnimation)
                    .bind(RatingAnimationProperties::numberStar, to = remember { mutableFloatStateOf(3f) }),
                modifier = Modifier.fillMaxWidth().testTag("fitted-canvas")
            )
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

@Composable
private fun LoadErrorFixture() {
    var missingFailed by remember { mutableStateOf(false) }
    var loadingCount by remember { mutableIntStateOf(0) }
    var failureCount by remember { mutableIntStateOf(0) }
    var diagnosticCount by remember { mutableIntStateOf(0) }
    var invalidFailed by remember { mutableStateOf(false) }
    var ready by remember { mutableStateOf(false) }
    val missing = remember {
        object : AndroidRivePath {
            override val resource = "missing"
            override val artboardName: String? = null
            override val stateMachineName: String? = null
            override val size = RiveSize(100.0, 30.0)
            override val androidSource = AndroidRiveSource.Asset("missing-fixture.riv")
        }
    }
    val invalid = remember {
        object : AndroidRivePath by RiveAssets.RatingAnimationAll.Simple.StateMachine1 {
            override val stateMachineName = "missing-state-machine"
            override val size = RiveSize(100.0, 30.0)
        }
    }
    Column(Modifier.fillMaxSize().padding(12.dp)) {
        // The default error slot and default log handler must keep the host alive.
        RiveAssetView(missing, onLoadStateChange = { missingFailed = it is RiveAssetLoadState.Failed })
        Text("Missing file failed: $missingFailed")
        // Explicit native state-machine creation reports failure rather than silently drawing blank.
        RiveAssetView(invalid,
            onLoadStateChange = { state ->
                if (state == RiveAssetLoadState.Loading) loadingCount++
                invalidFailed = state is RiveAssetLoadState.Failed
            },
            onFailure = { failureCount++ }, onDiagnostic = { diagnosticCount++ },
            error = { Text("Custom failure UI") })
        Text("Invalid machine: $invalidFailed / $loadingCount / $failureCount / $diagnosticCount")
        RiveAssetView(RiveAssets.RatingAnimationAll.Simple.StateMachine1,
            modifier = Modifier.width(120.dp).height(60.dp),
            onLoadStateChange = { ready = it == RiveAssetLoadState.Ready })
        Text("Valid animation ready: $ready")
    }
}
