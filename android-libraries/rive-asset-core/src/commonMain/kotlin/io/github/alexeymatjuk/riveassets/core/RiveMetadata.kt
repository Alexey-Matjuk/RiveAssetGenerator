package io.github.alexeymatjuk.riveassets.core

/** The generated file singleton is also its metadata entry. */
interface RiveAsset : RivePath {
    val identifier: String
    val metadata: RiveMetadata
    override val artboardName: String? get() = null
    override val stateMachineName: String? get() = null
    override val size: RiveSize get() = metadata.artboards[0].size
}
data class RiveMetadata(
    val majorVersion: Int, val minorVersion: Int, val artboards: List<RiveArtboard>,
    val unknownObjectTypes: List<Int>, val viewModels: List<RiveViewModel>,
    val enums: List<RiveEnumDefinition> = emptyList()
)
data class RiveSize(val width: Double, val height: Double)
data class RiveArtboard(
    val name: String, val width: Double, val height: Double, val viewModelIndex: Int?,
    val timelines: List<RiveTimeline>, val stateMachines: List<RiveStateMachine>
) {
    val size: RiveSize get() = RiveSize(width, height)
}
data class RiveTimeline(
    val name: String, val frames: Int, val fps: Int, val speed: Double, val loopMode: Int,
    val workStart: Int?, val workEnd: Int?, val duration: Double
)
data class RiveStateMachine(val name: String)
data class RiveViewModel(
    val name: String, val properties: List<RiveProperty>,
    val instances: List<RiveViewModelInstance> = emptyList(), val isGlobal: Boolean = false
)
data class RiveProperty(
    val name: String, val type: String, val viewModelIndex: Int? = null, val enumIndex: Int? = null
)
data class RiveViewModelInstance(val name: String, val index: Int, val isDefault: Boolean)
data class RiveEnumDefinition(val name: String, val cases: List<String>)

/** One scoped local selection. Null names let the SDK choose authored defaults. */
interface RivePath {
    val resource: String
    val artboardName: String?
    val stateMachineName: String?
    val size: RiveSize
}

/** A selected artboard inherits shared sizing and resource behavior from its owner. */
interface RiveArtboardPath : RivePath {
    val asset: RiveAsset
    val metadata: RiveArtboard
    override val resource: String get() = asset.resource
    override val artboardName: String get() = metadata.name
    override val stateMachineName: String? get() = null
    override val size: RiveSize get() = metadata.size
}

/** A selected state machine shares its owning artboard's layout. */
interface RiveStateMachinePath : RivePath {
    val artboard: RiveArtboardPath
    val asset: RiveAsset get() = artboard.asset
    val metadata: RiveStateMachine
    override val resource: String get() = asset.resource
    override val artboardName: String get() = artboard.artboardName
    override val stateMachineName: String get() = metadata.name
    override val size: RiveSize get() = artboard.size
}
