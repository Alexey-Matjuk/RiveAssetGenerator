package io.github.alexeymatjuk.riveassets;

/** Shared presentation controls, deliberately independent of loaded native resource identity. */
final class AndroidPresentationCatalog {
    private AndroidPresentationCatalog() {}

    static String render() {
        return """

            /** Defaults inherited by generated asset views; standalone Rive overloads remain explicit. */
            val LocalRiveFrameRate = compositionLocalOf<RiveFrameRate> { RiveFrameRate.Unbounded }
            val LocalRivePaused = compositionLocalOf { false }
            val LocalRiveRespectReducedMotion = compositionLocalOf { false }

            private data class RivePresentation(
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
                        finally { if (observing) resolver.unregisterContentObserver(observer) }
                    }
                    try {
                        lifecycle.addObserver(lifecycleObserver)
                        // Catch a change between the first read and registration, and refresh
                        // on resume if the platform deferred any settings notifications.
                        refresh()
                    } catch (failure: Throwable) {
                        close()
                        throw failure
                    }
                    onDispose { close() }
                }
                return disabled
            }

            @Composable
            private fun assetPresentation(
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
                val w = parent.constrainWidth(with(density) { width.dp.roundToPx() }.coerceAtMost(Constraints.Infinity - 1))
                val h = parent.constrainHeight(with(density) { height.dp.roundToPx() }.coerceAtMost(Constraints.Infinity - 1))
                // Compose packs constraints into a Long. In a scroll's unbounded axis,
                // even malformed huge artboards must not exceed representable dimensions.
                val fitted = if (parent.hasBoundedHeight && !parent.hasBoundedWidth)
                    Constraints.fitPrioritizingHeight(w, w, h, h)
                else Constraints.fitPrioritizingWidth(w, w, h, h)
                // Keep an imposed minimum even when a pathological natural size cannot fit.
                return if (fitted.minWidth >= parent.minWidth && fitted.minHeight >= parent.minHeight)
                    fitted
                else Constraints.fixed(parent.minWidth, parent.minHeight)
            }

            /** Keep the authored default footprint even during loading/error; standard Modifier overrides it. */
            @Composable
            private fun RiveAssetContainer(size: RiveSize, modifier: Modifier, content: @Composable () -> Unit) {
                Layout(content = content, modifier = modifier) { measurables, incoming ->
                    val target = naturalRiveConstraints(size, this, incoming)
                    val placeables = measurables.map { it.measure(target) }
                    val width = target.constrainWidth(placeables.maxOfOrNull { it.width } ?: target.minWidth)
                    val height = target.constrainHeight(placeables.maxOfOrNull { it.height } ?: target.minHeight)
                    layout(width, height) { placeables.forEach { it.placeRelative(0, 0) } }
                }
            }

            @Composable
            private fun RenderNativeRive(
                file: RiveFile, presentation: RivePresentation,
                board: Artboard? = null, machine: StateMachine? = null, instance: ViewModelInstance? = null
            ) = NativeRive(
                file, modifier = presentation.modifier, playing = presentation.playing,
                artboard = board, stateMachine = machine, viewModelInstance = instance,
                fit = presentation.fit, backgroundColor = presentation.backgroundColor,
                pointerInputMode = presentation.pointerInputMode, frameRate = presentation.frameRate,
                semantics = presentation.semantics, focus = presentation.focus
            )
            """;
    }
}
