import Foundation

/// Runtime-independent inventory of metadata observed in a .riv file.
public struct RiveFileMetadata: Codable, Equatable, Sendable {
    public let majorVersion: Int
    public let minorVersion: Int
    public let artboards: [Artboard]
    public let unknownObjectTypes: [Int]
    public let viewModels: [ViewModel]


    /// Keep the shape and scoped names needed for native loading; omit
    /// optional inspection details from generated catalogs, not the reader.
    func coreOnly() -> Self {
        .init(majorVersion: majorVersion, minorVersion: minorVersion, artboards: artboards.map { board in
            .init(name: board.name, width: board.width, height: board.height,
                  stateMachines: board.stateMachines.map { .init(name: $0.name) })
        }, unknownObjectTypes: unknownObjectTypes, viewModels: [])
    }

    public struct Artboard: Codable, Equatable, Sendable {
        public var name: String
        public var width: Double
        public var height: Double
        public var viewModelIndex: Int?
        public var timelines: [Timeline] = []
        public var stateMachines: [StateMachine] = []
    }

    public struct Timeline: Codable, Equatable, Sendable {
        public enum LoopMode: Int, Codable, Sendable { case once, loop, pingPong }
        public let name: String
        public let frames: Int
        public let fps: Int
        public let speed: Double
        public let loopMode: LoopMode
        public let workStart: Int?
        public let workEnd: Int?

        public let duration: Double

        init(name: String, frames: Int, fps: Int, speed: Double, loopMode: LoopMode, workStart: Int?, workEnd: Int?) {
            self.name = name; self.frames = frames; self.fps = fps; self.speed = speed
            self.loopMode = loopMode; self.workStart = workStart; self.workEnd = workEnd
            duration = Double((workEnd ?? frames) - (workStart ?? 0)) / Double(fps) / abs(speed)
        }
    }

    public struct StateMachine: Codable, Equatable, Sendable {
        public var name: String
        /// Direct numerical equality conditions into animation states. This is
        /// not a full state-machine interpreter (e.g. blend trees are not routes).
        public var numericRoutes: [NumericRoute] = []
    }

    public struct NumericRoute: Codable, Equatable, Sendable {
        public let layer: String
        public let layerIndex: Int
        public let sourceState: Int
        public let destinationState: Int
        public let timelineIndex: Int
        public let value: Double
        public let numberBindingPath: [Int]?
        public let triggerBindingPaths: [[Int]]
        /// Optional direct root property name. Raw index paths stay authoritative.
        public var numberPropertyName: String?
        /// Positionally aligned with triggerBindingPaths; unresolved names are nil.
        public let triggerPropertyNames: [String?]
    }

    public struct ViewModel: Codable, Equatable, Sendable {
        public let name: String
        public var properties: [Property] = []

        public struct Property: Codable, Equatable, Sendable {
            public let name: String
            public let type: String
        }
    }
}

public struct RiveMetadataError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
