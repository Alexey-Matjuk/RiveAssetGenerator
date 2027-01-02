package io.github.alexeymatjuk.riveassets.runtime

import io.github.alexeymatjuk.riveassets.core.*
import android.graphics.Color
import androidx.annotation.RawRes
import androidx.compose.runtime.Composable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import androidx.lifecycle.compose.LocalLifecycleOwner
import app.rive.Fit
import app.rive.RiveFrameRate
import app.rive.RivePointerInputMode
import app.rive.RiveSemanticsMode
import app.rive.RiveFocusMode
import app.rive.Result
import app.rive.RiveFile
import app.rive.RiveFileSource
import app.rive.core.CommandQueue
import app.rive.rememberArtboardResult
import app.rive.rememberRiveFile
import app.rive.rememberStateMachineResult
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext

/** Source is generated from the module's declared main packaging. */
sealed interface AndroidRiveSource {
    data class Raw(@RawRes val id: Int) : AndroidRiveSource
    data class Asset(val path: String) : AndroidRiveSource
}

interface AndroidRivePath : RivePath {
    val androidSource: AndroidRiveSource
}

interface AndroidRiveAsset : RiveAsset, AndroidRivePath
interface AndroidRiveArtboardPath : RiveArtboardPath, AndroidRivePath {
    override val asset: AndroidRiveAsset
    override val androidSource: AndroidRiveSource get() = asset.androidSource
}
interface AndroidRiveStateMachinePath : RiveStateMachinePath, AndroidRivePath {
    override val artboard: AndroidRiveArtboardPath
    override val asset: AndroidRiveAsset get() = artboard.asset
    override val androidSource: AndroidRiveSource get() = artboard.androidSource
}

@Composable
fun Rive(
    @RawRes resourceId: Int,
    worker: CommandQueue,
    modifier: Modifier = Modifier,
    playing: Boolean = true,
    fit: Fit = Fit.Contain(),
    loading: @Composable () -> Unit = {},
    error: @Composable (Throwable) -> Unit = {},
    frameRate: RiveFrameRate = RiveFrameRate.Unbounded,
    backgroundColor: Int = Color.TRANSPARENT,
    pointerInputMode: RivePointerInputMode = RivePointerInputMode.Consume,
    semantics: RiveSemanticsMode = RiveSemanticsMode.Off,
    focus: RiveFocusMode = RiveFocusMode.Off,
    onLoadStateChange: (RiveAssetLoadState) -> Unit = {},
    onFailure: (Throwable) -> Unit = ::logRiveFailure,
    onDiagnostic: (Throwable) -> Unit = ::logRiveDiagnostic
) {
    val presentation = RivePresentation(modifier, playing, fit, frameRate, backgroundColor, pointerInputMode, semantics, focus)
    val feedback = RiveRenderFeedback(remember(resourceId, worker) { RiveLoadObserver() },
        loading, error, onLoadStateChange, onFailure, onDiagnostic)
    RenderRiveSource(RiveFileSource.RawRes.from(resourceId), worker, null, null, presentation, feedback)
}

@Composable
fun Rive(
    path: AndroidRivePath,
    worker: CommandQueue,
    modifier: Modifier = Modifier,
    playing: Boolean = true,
    fit: Fit = Fit.Contain(),
    loading: @Composable () -> Unit = {},
    error: @Composable (Throwable) -> Unit = {},
    frameRate: RiveFrameRate = RiveFrameRate.Unbounded,
    backgroundColor: Int = Color.TRANSPARENT,
    pointerInputMode: RivePointerInputMode = RivePointerInputMode.Consume,
    semantics: RiveSemanticsMode = RiveSemanticsMode.Off,
    focus: RiveFocusMode = RiveFocusMode.Off,
    onLoadStateChange: (RiveAssetLoadState) -> Unit = {},
    onFailure: (Throwable) -> Unit = ::logRiveFailure,
    onDiagnostic: (Throwable) -> Unit = ::logRiveDiagnostic
) {
    val presentation = RivePresentation(modifier, playing, fit, frameRate, backgroundColor, pointerInputMode, semantics, focus)
    val feedback = RiveRenderFeedback(remember(path, worker) { RiveLoadObserver() },
        loading, error, onLoadStateChange, onFailure, onDiagnostic)
    RenderAndroidPath(path, worker, presentation, feedback, null)
}

/** Native playback with inherited presentation and a lifecycle-shared default worker. */
@Composable
fun RiveAssetView(
    path: AndroidRivePath,
    worker: CommandQueue? = null,
    modifier: Modifier = Modifier,
    playing: Boolean? = null,
    fit: Fit = Fit.Contain(),
    loading: @Composable () -> Unit = {},
    error: @Composable (Throwable) -> Unit = {},
    frameRate: RiveFrameRate? = null,
    respectReducedMotion: Boolean? = null,
    backgroundColor: Int = Color.TRANSPARENT,
    pointerInputMode: RivePointerInputMode = RivePointerInputMode.Consume,
    semantics: RiveSemanticsMode = RiveSemanticsMode.Off,
    focus: RiveFocusMode = RiveFocusMode.Off,
    onLoadStateChange: (RiveAssetLoadState) -> Unit = {},
    onFailure: (Throwable) -> Unit = ::logRiveFailure,
    onDiagnostic: (Throwable) -> Unit = ::logRiveDiagnostic
) {
    val presentation = assetPresentation(playing, fit, frameRate, respectReducedMotion, backgroundColor, pointerInputMode, semantics, focus)
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val feedback = RiveRenderFeedback(remember(path, worker, lifecycle) { RiveLoadObserver() },
        loading, error, onLoadStateChange, onFailure, onDiagnostic)
    RiveAssetContainer(path.size, modifier) {
        WithAssetWorker(worker, { feedback.Loading() }, { feedback.Failed(it) }) { resolved ->
            RenderAndroidPath(path, resolved, presentation, feedback, null)
        }
    }
}

@Composable
fun RiveAssetView(
    configuration: RiveConfiguration<*>,
    worker: CommandQueue? = null,
    modifier: Modifier = Modifier,
    playing: Boolean? = null,
    fit: Fit = Fit.Contain(),
    loading: @Composable () -> Unit = {},
    error: @Composable (Throwable) -> Unit = {},
    frameRate: RiveFrameRate? = null,
    respectReducedMotion: Boolean? = null,
    backgroundColor: Int = Color.TRANSPARENT,
    pointerInputMode: RivePointerInputMode = RivePointerInputMode.Consume,
    semantics: RiveSemanticsMode = RiveSemanticsMode.Off,
    focus: RiveFocusMode = RiveFocusMode.Off,
    onLoadStateChange: (RiveAssetLoadState) -> Unit = {},
    onFailure: (Throwable) -> Unit = ::logRiveFailure,
    onDiagnostic: (Throwable) -> Unit = ::logRiveDiagnostic
) {
    val presentation = assetPresentation(playing, fit, frameRate, respectReducedMotion, backgroundColor, pointerInputMode, semantics, focus)
    val lifecycle = LocalLifecycleOwner.current.lifecycle
    val feedback = RiveRenderFeedback(remember(configuration.path, configuration.source, worker, lifecycle) { RiveLoadObserver() },
        loading, error, onLoadStateChange, onFailure, onDiagnostic)
    RiveAssetContainer(configuration.size, modifier) {
        WithAssetWorker(worker, { feedback.Loading() }, { feedback.Failed(it) }) { resolved ->
            // A source/worker/preset change owns a fresh mount even on A -> B -> A.
            // Presentation changes never enter this key.
            key(configuration.path, configuration.source, resolved) {
                RenderAndroidPath(configuration.path, resolved, presentation, feedback, configuration)
            }
        }
    }
}

@Composable
private fun RenderAndroidPath(
    path: AndroidRivePath, worker: CommandQueue, presentation: RivePresentation,
    feedback: RiveRenderFeedback,
    configuration: RiveConfiguration<*>?
) {
    when (val source = path.androidSource) {
        is AndroidRiveSource.Raw -> RenderRiveSource(
            RiveFileSource.RawRes.from(source.id), worker, path.artboardName, path.stateMachineName,
            presentation, feedback, configuration
        )
        is AndroidRiveSource.Asset -> {
            val manager = LocalContext.current.assets
            key(manager, source.path) {
                val bytes by produceState<Result<ByteArray>>(Result.Loading) {
                    value = try {
                        Result.Success(withContext(Dispatchers.IO) { manager.open(source.path).use { it.readBytes() } })
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (failure: Exception) {
                        Result.Error(failure)
                    }
                }
                when (val result = bytes) {
                    is Result.Loading -> feedback.Loading()
                    is Result.Error -> feedback.Failed(result.throwable)
                    is Result.Success -> RenderRiveSource(
                        RiveFileSource.Bytes(result.value), worker, path.artboardName, path.stateMachineName,
                        presentation, feedback, configuration
                    )
                }
            }
        }
    }
}

@Composable
private fun RenderRiveSource(
    source: RiveFileSource, worker: CommandQueue, artboardName: String?, machineName: String?,
    presentation: RivePresentation, feedback: RiveRenderFeedback,
    configuration: RiveConfiguration<*>? = null
) {
    when (val loaded = rememberRiveFile(source, worker)) {
        is Result.Loading -> feedback.Loading()
        is Result.Error -> feedback.Failed(loaded.throwable)
        is Result.Success -> {
            val file = loaded.value
            // Resolve authored defaults explicitly as well: the stock composable
            // deliberately does not surface implicit resource creation failures.
            when (val board = rememberArtboardResult(file, artboardName)) {
                is Result.Loading -> feedback.Loading()
                is Result.Error -> feedback.Failed(board.throwable)
                is Result.Success -> when (val machine = rememberStateMachineResult(board.value, machineName)) {
                    is Result.Loading -> feedback.Loading()
                    is Result.Error -> feedback.Failed(machine.throwable)
                    is Result.Success -> if (configuration == null) {
                        feedback.Ready()
                        RenderNativeRive(file, presentation, board.value, machine.value)
                    } else {
                        RenderBoundRive(file, board.value, machine.value, configuration, worker, presentation, feedback)
                    }
                }
            }
        }
    }
}
