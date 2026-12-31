package io.github.alexeymatjuk.riveassets.runtime

import io.github.alexeymatjuk.riveassets.core.*
import android.graphics.Color
import androidx.annotation.RawRes
import androidx.compose.runtime.Composable
import androidx.compose.runtime.setValue
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.produceState
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.LocalContext
import app.rive.Artboard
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
    error: @Composable (Throwable) -> Unit = { throw it },
    frameRate: RiveFrameRate = RiveFrameRate.Unbounded,
    backgroundColor: Int = Color.TRANSPARENT,
    pointerInputMode: RivePointerInputMode = RivePointerInputMode.Consume,
    semantics: RiveSemanticsMode = RiveSemanticsMode.Off,
    focus: RiveFocusMode = RiveFocusMode.Off
) {
    val presentation = RivePresentation(modifier, playing, fit, frameRate, backgroundColor, pointerInputMode, semantics, focus)
    RenderRiveSource(RiveFileSource.RawRes.from(resourceId), worker, null, null, presentation, loading, error)
}

@Composable
fun Rive(
    path: AndroidRivePath,
    worker: CommandQueue,
    modifier: Modifier = Modifier,
    playing: Boolean = true,
    fit: Fit = Fit.Contain(),
    loading: @Composable () -> Unit = {},
    error: @Composable (Throwable) -> Unit = { throw it },
    frameRate: RiveFrameRate = RiveFrameRate.Unbounded,
    backgroundColor: Int = Color.TRANSPARENT,
    pointerInputMode: RivePointerInputMode = RivePointerInputMode.Consume,
    semantics: RiveSemanticsMode = RiveSemanticsMode.Off,
    focus: RiveFocusMode = RiveFocusMode.Off
) {
    val presentation = RivePresentation(modifier, playing, fit, frameRate, backgroundColor, pointerInputMode, semantics, focus)
    RenderAndroidPath(path, worker, presentation, loading, error, null)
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
    error: @Composable (Throwable) -> Unit = { throw it },
    frameRate: RiveFrameRate? = null,
    respectReducedMotion: Boolean? = null,
    backgroundColor: Int = Color.TRANSPARENT,
    pointerInputMode: RivePointerInputMode = RivePointerInputMode.Consume,
    semantics: RiveSemanticsMode = RiveSemanticsMode.Off,
    focus: RiveFocusMode = RiveFocusMode.Off
) {
    val presentation = assetPresentation(playing, fit, frameRate, respectReducedMotion, backgroundColor, pointerInputMode, semantics, focus)
    RiveAssetContainer(path.size, modifier) {
        WithAssetWorker(worker, loading, error) { resolved ->
            RenderAndroidPath(path, resolved, presentation, loading, error, null)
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
    error: @Composable (Throwable) -> Unit = { throw it },
    frameRate: RiveFrameRate? = null,
    respectReducedMotion: Boolean? = null,
    backgroundColor: Int = Color.TRANSPARENT,
    pointerInputMode: RivePointerInputMode = RivePointerInputMode.Consume,
    semantics: RiveSemanticsMode = RiveSemanticsMode.Off,
    focus: RiveFocusMode = RiveFocusMode.Off
) {
    val presentation = assetPresentation(playing, fit, frameRate, respectReducedMotion, backgroundColor, pointerInputMode, semantics, focus)
    RiveAssetContainer(configuration.path.size, modifier) {
        WithAssetWorker(worker, loading, error) { resolved ->
            // A source/worker/preset change owns a fresh mount even on A -> B -> A.
            // Presentation changes never enter this key.
            key(configuration.path, configuration.source, resolved) {
                RenderAndroidPath(configuration.path, resolved, presentation, loading, error, configuration)
            }
        }
    }
}

@Composable
private fun RenderAndroidPath(
    path: AndroidRivePath, worker: CommandQueue, presentation: RivePresentation,
    loading: @Composable () -> Unit, error: @Composable (Throwable) -> Unit,
    configuration: RiveConfiguration<*>?
) {
    when (val source = path.androidSource) {
        is AndroidRiveSource.Raw -> RenderRiveSource(
            RiveFileSource.RawRes.from(source.id), worker, path.artboardName, path.stateMachineName,
            presentation, loading, error, configuration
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
                    is Result.Loading -> loading()
                    is Result.Error -> error(result.throwable)
                    is Result.Success -> RenderRiveSource(
                        RiveFileSource.Bytes(result.value), worker, path.artboardName, path.stateMachineName,
                        presentation, loading, error, configuration
                    )
                }
            }
        }
    }
}

@Composable
private fun RenderRiveSource(
    source: RiveFileSource, worker: CommandQueue, artboardName: String?, machineName: String?,
    presentation: RivePresentation,
    loading: @Composable () -> Unit, error: @Composable (Throwable) -> Unit,
    configuration: RiveConfiguration<*>? = null
) {
    when (val loaded = rememberRiveFile(source, worker)) {
        is Result.Loading -> loading()
        is Result.Error -> error(loaded.throwable)
        is Result.Success -> {
            val file = loaded.value
            if (configuration != null) {
                when (val board = rememberArtboardResult(file, artboardName)) {
                    is Result.Loading -> loading()
                    is Result.Error -> error(board.throwable)
                    is Result.Success -> when (val machine = rememberStateMachineResult(board.value, machineName)) {
                        is Result.Loading -> loading()
                        is Result.Error -> error(machine.throwable)
                        is Result.Success -> RenderBoundRive(file, board.value, machine.value, configuration,
                            worker, presentation, loading, error)
                    }
                }
            } else if (artboardName == null) {
                RenderNativeRive(file, presentation)
            } else {
                when (val board = rememberArtboardResult(file, artboardName)) {
                    is Result.Loading -> loading()
                    is Result.Error -> error(board.throwable)
                    is Result.Success -> RenderRiveArtboard(file, board.value, machineName, presentation, loading, error)
                }
            }
        }
    }
}

@Composable
private fun RenderRiveArtboard(
    file: RiveFile, board: Artboard, machineName: String?, presentation: RivePresentation,
    loading: @Composable () -> Unit, error: @Composable (Throwable) -> Unit
) {
    if (machineName == null) {
        RenderNativeRive(file, presentation, board = board)
    } else {
        when (val machine = rememberStateMachineResult(board, machineName)) {
            is Result.Loading -> loading()
            is Result.Error -> error(machine.throwable)
            is Result.Success -> RenderNativeRive(file, presentation, board = board, machine = machine.value)
        }
    }
}
