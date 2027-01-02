package io.github.alexeymatjuk.riveassets.runtime

import io.github.alexeymatjuk.riveassets.core.*
import android.content.ContentResolver
import android.database.ContentObserver
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import androidx.compose.runtime.Composable
import androidx.compose.runtime.compositionLocalOf
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.runtime.getValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.layout.Layout
import androidx.compose.ui.unit.Constraints
import androidx.compose.ui.unit.Density
import androidx.compose.ui.unit.constrainWidth
import androidx.compose.ui.unit.constrainHeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.Lifecycle
import androidx.lifecycle.LifecycleEventObserver
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.rive.Artboard
import app.rive.Fit
import app.rive.RiveFrameRate
import app.rive.RivePointerInputMode
import app.rive.RiveSemanticsMode
import app.rive.RiveFocusMode
import app.rive.Rive as NativeRive
import app.rive.RiveFile
import app.rive.StateMachine
import app.rive.ViewModelInstance
import kotlinx.coroutines.flow.map
import kotlin.math.roundToInt

val LocalRiveFrameRate = compositionLocalOf<RiveFrameRate> { RiveFrameRate.Unbounded }
val LocalRivePaused = compositionLocalOf { false }
val LocalRiveRespectReducedMotion = compositionLocalOf { false }

internal data class RivePresentation(
    val modifier: Modifier,
    val playing: Boolean,
    val fit: Fit,
    val frameRate: RiveFrameRate,
    val backgroundColor: Int,
    val pointerInputMode: RivePointerInputMode,
    val semantics: RiveSemanticsMode,
    val focus: RiveFocusMode
)

internal fun resolveRivePlaying(
    localPlaying: Boolean?,
    inheritedPaused: Boolean,
    respectReducedMotion: Boolean,
    systemReducedMotion: Boolean
): Boolean = (localPlaying ?: !inheritedPaused) && !(respectReducedMotion && systemReducedMotion)

private fun readRiveSystemReducedMotion(resolver: ContentResolver): Boolean = try {
    Settings.Global.getFloat(resolver, Settings.Global.ANIMATOR_DURATION_SCALE, 1f) == 0f
} catch (_: RuntimeException) {
    false
}

/** Opt-in observation of Android's animation-disabled setting, not a custom clock. */
@Composable
private fun rememberRiveSystemReducedMotion(respect: Boolean): Boolean {
    if (!respect) return false
    val context = LocalContext.current
    val resolver = (context.applicationContext ?: context).contentResolver
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    var disabled by remember(resolver) { mutableStateOf(readRiveSystemReducedMotion(resolver)) }
    DisposableEffect(resolver, lifecycle) {
        var active = true
        fun refresh() {
            if (active) disabled = readRiveSystemReducedMotion(resolver)
        }
        val observer = object : ContentObserver(Handler(Looper.getMainLooper())) {
            override fun onChange(selfChange: Boolean) = refresh()
        }
        val lifecycleObserver = LifecycleEventObserver { _, event ->
            if (event == Lifecycle.Event.ON_RESUME) refresh()
        }
        val observing = try {
            resolver.registerContentObserver(
                Settings.Global.getUriFor(Settings.Global.ANIMATOR_DURATION_SCALE),
                false, observer
            )
            true
        } catch (_: RuntimeException) {
            false
        }
        fun close() {
            if (!active) return
            active = false
            try { lifecycle.removeObserver(lifecycleObserver) }
            catch (failure: RuntimeException) { logRiveDiagnostic(failure) }
            if (observing) {
                try { resolver.unregisterContentObserver(observer) }
                catch (failure: RuntimeException) { logRiveDiagnostic(failure) }
            }
        }
        try {
            lifecycle.addObserver(lifecycleObserver)
            // Catch a change between the first read and registration, and refresh
            // on resume if the platform deferred any settings notifications.
            refresh()
        } catch (failure: RuntimeException) {
            close()
            disabled = false
            logRiveDiagnostic(failure)
        }
        onDispose { close() }
    }
    return disabled
}

@Composable
internal fun assetPresentation(
    playing: Boolean?, fit: Fit, frameRate: RiveFrameRate?, respectReducedMotion: Boolean?,
    backgroundColor: Int, pointerInputMode: RivePointerInputMode,
    semantics: RiveSemanticsMode, focus: RiveFocusMode
): RivePresentation {
    val respect = respectReducedMotion ?: LocalRiveRespectReducedMotion.current
    return RivePresentation(
        Modifier,
        resolveRivePlaying(playing, LocalRivePaused.current, respect, rememberRiveSystemReducedMotion(respect)),
        fit, frameRate ?: LocalRiveFrameRate.current, backgroundColor, pointerInputMode, semantics, focus
    )
}

/** Natural artboard units are Compose dp; caller/parent constraints always take precedence. */
internal fun naturalRiveConstraints(size: RiveSize, density: Density, parent: Constraints): Constraints {
    val width = size.width.toFloat()
    val height = size.height.toFloat()
    if (!width.isFinite() || !height.isFinite() || width <= 0f || height <= 0f) return parent
    // A tight constraint from a standard modifier (width, height, fillMaxWidth,
    // fillMaxHeight, etc.) resizes the free axis in the authored proportions.
    // With neither axis fixed, keep the existing natural-size behavior; with
    // both fixed, respect the caller's rectangle and leave Fit to the renderer.
    val widthOnly = parent.hasFixedWidth && !parent.hasFixedHeight
    val heightOnly = parent.hasFixedHeight && !parent.hasFixedWidth
    val preferredWidth = if (heightOnly) (parent.minHeight.toDouble() * width / height).roundToInt()
        else with(density) { width.dp.roundToPx() }
    val preferredHeight = if (widthOnly) (parent.minWidth.toDouble() * height / width).roundToInt()
        else with(density) { height.dp.roundToPx() }
    val w = parent.constrainWidth(preferredWidth.coerceAtMost(Constraints.Infinity - 1))
    val h = parent.constrainHeight(preferredHeight.coerceAtMost(Constraints.Infinity - 1))
    // Compose packs constraints into a Long. In a scroll's unbounded axis,
    // even malformed huge artboards must not exceed representable dimensions.
    val fitted = if (heightOnly || (parent.hasBoundedHeight && !parent.hasBoundedWidth))
        Constraints.fitPrioritizingHeight(w, w, h, h)
    else Constraints.fitPrioritizingWidth(w, w, h, h)
    // Keep an imposed minimum even when a pathological natural size cannot fit.
    return if (fitted.minWidth >= parent.minWidth && fitted.minHeight >= parent.minHeight)
        fitted
    else Constraints.fixed(parent.minWidth, parent.minHeight)
}

/** Keep the authored default footprint even during loading/error; standard Modifier overrides it. */
@Composable
internal fun RiveAssetContainer(size: RiveSize, modifier: Modifier, content: @Composable () -> Unit) {
    Layout(content = content, modifier = modifier) { measurables, incoming ->
        val target = naturalRiveConstraints(size, this, incoming)
        val placeables = measurables.map { it.measure(target) }
        val width = target.constrainWidth(placeables.maxOfOrNull { it.width } ?: target.minWidth)
        val height = target.constrainHeight(placeables.maxOfOrNull { it.height } ?: target.minHeight)
        layout(width, height) { placeables.forEach { it.placeRelative(0, 0) } }
    }
}

@Composable
internal fun RenderNativeRive(
    file: RiveFile, presentation: RivePresentation,
    board: Artboard? = null, machine: StateMachine? = null, instance: ViewModelInstance? = null
) = NativeRive(
    file, modifier = presentation.modifier, playing = presentation.playing,
    artboard = board, stateMachine = machine, viewModelInstance = instance,
    fit = presentation.fit, backgroundColor = presentation.backgroundColor,
    pointerInputMode = presentation.pointerInputMode, frameRate = presentation.frameRate,
    semantics = presentation.semantics, focus = presentation.focus
)
