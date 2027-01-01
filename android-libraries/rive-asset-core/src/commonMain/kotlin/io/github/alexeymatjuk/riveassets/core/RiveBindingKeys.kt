package io.github.alexeymatjuk.riveassets.core

class RivePreset constructor(val metadata: RiveViewModelInstance) {
    val name: String get() = metadata.name
}

class RiveModel<P, I> constructor(
    val metadata: RiveViewModel,
    val properties: P,
    val instances: I,
    triggerKeys: (P) -> List<RiveTriggerKey>
) {
    val triggerKeys = triggerKeys(properties)
    val name: String get() = metadata.name
    val hasDefault: Boolean get() = metadata.instances.any { it.isDefault }
}

/** A typed scalar property descriptor, with no platform SDK or UI dependency. */
sealed class RiveBindingKey<T : Any>(val path: String) {
    class Number internal constructor(path: String) : RiveBindingKey<Float>(path)
    class Text internal constructor(path: String) : RiveBindingKey<String>(path)
    class BooleanValue internal constructor(path: String) : RiveBindingKey<Boolean>(path)
    class Color internal constructor(path: String) : RiveBindingKey<Int>(path)
    class Enumeration<T : Any> internal constructor(path: String, val decode: (String) -> T, val encode: (T) -> String) : RiveBindingKey<T>(path)

    companion object {
        fun number(path: String): RiveBindingKey<Float> = Number(path)
        fun string(path: String): RiveBindingKey<String> = Text(path)
        fun boolean(path: String): RiveBindingKey<Boolean> = BooleanValue(path)
        /** Color is a packed AARRGGBB integer, as in the native Rive SDK. */
        fun color(path: String): RiveBindingKey<Int> = Color(path)
        fun <T : Any> enumeration(path: String, decode: (String) -> T, encode: (T) -> String): RiveBindingKey<T> = Enumeration(path, decode, encode)
    }
}

/** An authored trigger is an event, never a mutable value or Boolean binding. */
class RiveTriggerKey private constructor(val path: String) {
    companion object {
        fun trigger(path: String) = RiveTriggerKey(path)
    }
}
