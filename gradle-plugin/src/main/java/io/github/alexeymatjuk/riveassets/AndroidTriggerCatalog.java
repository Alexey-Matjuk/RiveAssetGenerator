package io.github.alexeymatjuk.riveassets;

/** Typed event listeners for authored Rive ViewModel trigger properties. */
final class AndroidTriggerCatalog {
    private AndroidTriggerCatalog() {}

    static String render() {
        return """

            /** An authored trigger is an event, never a mutable value or Boolean binding. */
            class RiveTriggerKey private constructor(internal val path: String) {
                companion object {
                    internal fun trigger(path: String) = RiveTriggerKey(path)
                }
            }

            internal suspend fun collectRiveTriggerEvents(events: Flow<Unit>, latest: () -> (() -> Unit)?) {
                // Unit values are distinct events, even when consecutive; never conflate,
                // distinctUntilChanged, or synthesize a value on collection.
                events.collect {
                    currentCoroutineContext().ensureActive()
                    latest()?.invoke()
                }
            }

            internal class RiveTriggerBinding(
                val property: RiveTriggerKey,
                val action: () -> Unit
            )

            @Composable
            private fun connectRiveTrigger(
                instance: ViewModelInstance, property: RiveTriggerKey, action: (() -> Unit)?
            ): Result<Unit> {
                val latest = rememberUpdatedState(action)
                var status by remember(instance, property.path) { mutableStateOf<Result<Unit>>(Result.Loading) }
                // Keep the native collector for the entire VMI lifetime, even while
                // the callback is absent. Drain delivered events against the latest
                // nullable callback, not a queued callback from another generation.
                LaunchedEffect(instance, property.path) {
                    try {
                        coroutineScope {
                            val subscription = launch(Dispatchers.Main.immediate, start = CoroutineStart.UNDISPATCHED) {
                                collectRiveTriggerEvents(instance.getTriggerFlow(property.path)) { latest.value }
                            }
                            // Start the SDK cold collector before supplying the instance to
                            // the renderer. A native name query is an ordered worker-queue
                            // fence, not a trigger read or fabricated initial emission.
                            yield()
                            instance.getViewModelName()
                            currentCoroutineContext().ensureActive()
                            status = Result.Success(Unit)
                            subscription.join()
                        }
                    } catch (cancelled: CancellationException) {
                        throw cancelled
                    } catch (failure: Exception) {
                        status = Result.Error(failure)
                    }
                }
                return status
            }
            """;
    }
}
