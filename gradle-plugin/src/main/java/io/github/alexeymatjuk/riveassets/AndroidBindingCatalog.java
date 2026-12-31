package io.github.alexeymatjuk.riveassets;

/** Runtime glue for the opt-in Compose source. Rendering remains entirely in the Rive SDK. */
final class AndroidBindingCatalog {
    private AndroidBindingCatalog() {}

    static String render() {
        return """
            /** Each generated selection exposes only its owning artboard's model schema. */
            sealed interface RiveBindablePath<M> : AndroidRivePath {
                val viewModels: M
            }

            class RivePreset internal constructor(val metadata: RiveViewModelInstance) {
                internal val name: String get() = metadata.name
            }

            class RiveModel<P, I> internal constructor(
                val metadata: RiveViewModel,
                internal val properties: P,
                internal val instances: I,
                triggerKeys: (P) -> List<RiveTriggerKey>
            ) {
                internal val triggerKeys = triggerKeys(properties)
                internal val name: String get() = metadata.name
                internal val hasDefault: Boolean get() = metadata.instances.any { it.isDefault }
            }

            enum class RiveBindingInitialSource { Binding, Rive }

            /** Typed property descriptors are created exclusively by the generated schema. */
            class RiveBindingKey<T : Any> private constructor(
                internal val path: String,
                internal val set: (ViewModelInstance, T) -> Unit,
                internal val read: suspend (ViewModelInstance, CommandQueue) -> T,
                internal val changes: (ViewModelInstance) -> Flow<T>
            ) {
                companion object {
                    internal fun number(path: String) = RiveBindingKey<Float>(path,
                        { instance, value -> instance.setNumber(path, value) },
                        { instance, worker -> worker.getNumberProperty(instance.instanceHandle, path) },
                        { instance -> instance.getNumberFlow(path) })
                    internal fun string(path: String) = RiveBindingKey<String>(path,
                        { instance, value -> instance.setString(path, value) },
                        { instance, worker -> worker.getStringProperty(instance.instanceHandle, path) },
                        { instance -> instance.getStringFlow(path) })
                    internal fun boolean(path: String) = RiveBindingKey<Boolean>(path,
                        { instance, value -> instance.setBoolean(path, value) },
                        { instance, worker -> worker.getBooleanProperty(instance.instanceHandle, path) },
                        { instance -> instance.getBooleanFlow(path) })
                    /** Color is a packed AARRGGBB integer, as in the native Rive SDK. */
                    internal fun color(path: String) = RiveBindingKey<Int>(path,
                        { instance, value -> instance.setColor(path, value) },
                        { instance, worker -> worker.getColorProperty(instance.instanceHandle, path) },
                        { instance -> instance.getColorFlow(path) })
                    internal fun <T : Any> enumeration(path: String, decode: (String) -> T, encode: (T) -> String) =
                        RiveBindingKey<T>(path,
                            { instance, value -> instance.setEnum(path, encode(value)) },
                            { instance, worker -> decode(worker.getEnumProperty(instance.instanceHandle, path)) },
                            { instance -> instance.getEnumFlow(path).map { decode(it) } })
                }
            }

            /** A single immutable selection, preset and list of bindings. */
            class RiveConfiguration<P> internal constructor(
                internal val path: AndroidRivePath,
                internal val source: ViewModelInstanceSource,
                private val properties: P,
                internal val triggerKeys: List<RiveTriggerKey>,
                internal val bindings: List<RiveBinding<*>> = emptyList(),
                internal val triggers: List<RiveTriggerBinding> = emptyList()
            ) {
                fun <T : Any> bind(
                    property: KProperty1<P, RiveBindingKey<T>>,
                    to: MutableState<T>,
                    initialSource: RiveBindingInitialSource = RiveBindingInitialSource.Binding
                ): RiveConfiguration<P> {
                    val key = property.get(properties)
                    require(bindings.none { it.property.path == key.path }) { "Already bound: ${key.path}" }
                    return RiveConfiguration(path, source, properties, triggerKeys, bindings + RiveBinding(key, to, initialSource), triggers)
                }

                /** Observe a native trigger firing. The latest callback for a path replaces the earlier one. */
                fun onTrigger(
                    property: KProperty1<P, RiveTriggerKey>,
                    action: () -> Unit
                ): RiveConfiguration<P> {
                    val key = property.get(properties)
                    val listener = RiveTriggerBinding(key, action)
                    val updated = if (triggers.none { it.property.path == key.path }) triggers + listener
                        else triggers.map { if (it.property.path == key.path) listener else it }
                    return RiveConfiguration(path, source, properties, triggerKeys, bindings, updated)
                }
            }

            fun <M, P, I> RiveBindablePath<M>.viewModel(
                model: KProperty1<M, RiveModel<P, I>>,
                instance: KProperty1<I, RivePreset>? = null
            ): RiveConfiguration<P> {
                val selected = model.get(viewModels)
                val source = ViewModelSource.Named(selected.name)
                val preset = instance?.get(selected.instances)
                val instanceSource = when {
                    preset != null -> source.namedInstance(preset.name)
                    selected.hasDefault -> source.defaultInstance()
                    else -> source.blankInstance()
                }
                return RiveConfiguration(this, instanceSource, selected.properties, selected.triggerKeys)
            }

            /** One serialized stream merger per property. A native notification is an invalidation,
             * not a value to replay: a fresh SDK read is a command-queue barrier after any write. */
            internal class RiveValueSynchronizer<T : Any>(
                private val currentTarget: () -> MutableState<T>,
                private val set: (T) -> Unit,
                private val read: suspend () -> T
            ) {
                private var lastTarget: MutableState<T>? = null
                private var lastValue: T? = null

                suspend fun reconcile(initialSource: RiveBindingInitialSource? = null) {
                    while (true) {
                        val destination = currentTarget()
                        val before = destination.value
                        val external = initialSource == RiveBindingInitialSource.Binding ||
                            (initialSource != RiveBindingInitialSource.Rive &&
                                (lastTarget !== destination || lastValue != before))
                        if (external) set(before)
                        val confirmed = read()
                        currentCoroutineContext().ensureActive()
                        // A new target or a slider edit while the SDK is reading takes priority;
                        // do not ever write the result to an invalidated destination.
                        if (currentTarget() !== destination || destination.value != before) continue
                        lastTarget = destination
                        lastValue = confirmed
                        if (before != confirmed) destination.value = confirmed
                        return
                    }
                }
            }

            /** Remembers only the native instance + synchronization lifetime, never an independent player. */
            internal class RiveBinding<T : Any>(
                val property: RiveBindingKey<T>,
                val target: MutableState<T>,
                val initialSource: RiveBindingInitialSource
            ) {
                @Composable
                fun connect(instance: ViewModelInstance, worker: CommandQueue): Result<Unit> {
                    // The latest destination, including a same-value replacement MutableState, is
                    // read after every suspension. A state edit never changes mount identity.
                    val latest = rememberUpdatedState(this)
                    var status by remember(instance, property.path, initialSource) {
                        mutableStateOf<Result<Unit>>(Result.Loading)
                    }
                    LaunchedEffect(instance, property.path, initialSource) {
                        try {
                            val synchronizer = RiveValueSynchronizer(
                                { latest.value.target },
                                { property.set(instance, it) },
                                { property.read(instance, worker) }
                            )
                            synchronizer.reconcile(initialSource)
                            // All initial native values are confirmed before Rive is presented.
                            status = Result.Success(Unit)
                            merge(
                                snapshotFlow { latest.value.target.let { it to it.value } }.map { Unit },
                                property.changes(instance).map { Unit }
                            ).conflate().collect { synchronizer.reconcile() }
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (failure: Exception) {
                            status = Result.Error(failure)
                        }
                    }
                    return status
                }
            }

            @Composable
            private fun RenderBoundRive(
                file: RiveFile, board: Artboard, machine: StateMachine, configuration: RiveConfiguration<*>,
                worker: CommandQueue, presentation: RivePresentation,
                loading: @Composable () -> Unit, error: @Composable (Throwable) -> Unit
            ) {
                when (val result = rememberViewModelInstanceResult(file, configuration.source)) {
                    is Result.Loading -> loading()
                    is Result.Error -> error(result.throwable)
                    is Result.Success -> key(result.value) {
                        val instance = result.value
                        val statuses = configuration.bindings.map { binding ->
                            // Property selection and startup authority participate in the effect
                            // identity, but slider values and destinations never do.
                            key(binding.property.path, binding.initialSource) { binding.connect(instance, worker) }
                        }
                        // Observe every finite authored trigger in the selected schema before
                        // playback. Native unsubscribe/re-subscribe can replay a fired flag.
                        val triggerStatuses = configuration.triggerKeys.map { property ->
                            val action = configuration.triggers.firstOrNull { it.property.path == property.path }?.action
                            key("trigger", property.path) { connectRiveTrigger(instance, property, action) }
                        }
                        var hasPresented by remember(instance) { mutableStateOf(false) }
                        val failure = (statuses + triggerStatuses).filterIsInstance<Result.Error>().firstOrNull()
                        when {
                            failure != null -> error(failure.throwable)
                            statuses.any { it is Result.Loading } -> loading()
                            // Wait for initial event listeners, but never replace a live
                            // renderer just to change its trigger subscriptions.
                            !hasPresented && triggerStatuses.any { it is Result.Loading } -> loading()
                            else -> {
                                if (!hasPresented) SideEffect { hasPresented = true }
                                RenderNativeRive(file, presentation, board, machine, instance)
                            }
                        }
                    }
                }
            }
            """;
    }
}
