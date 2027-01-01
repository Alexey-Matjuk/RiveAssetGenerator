import Foundation

/// Runtime-independent inventory of metadata observed in a .riv file.
public struct RiveFileMetadata: Codable, Equatable, Sendable {
    public let majorVersion: Int
    public let minorVersion: Int
    public let artboards: [Artboard]
    public let unknownObjectTypes: [Int]
    public let viewModels: [ViewModel]
    /// Runtime enum indexes are offsets into this file-level inventory.
    public var enums: [EnumDefinition] = []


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
    }

    public struct ViewModel: Codable, Equatable, Sendable {
        public let name: String
        public var properties: [Property] = []
        public var instances: [Instance] = []
        public var isGlobal: Bool = false

        public struct Property: Codable, Equatable, Sendable {
            public let name: String
            public let type: String
            /// Declared target of a nested ViewModel property, if known.
            public var viewModelIndex: Int? = nil
            /// File-level custom enum definition, if known.
            public var enumIndex: Int? = nil
        }

        public struct Instance: Codable, Equatable, Sendable {
            public let name: String
            public let index: Int
            public let isDefault: Bool
        }
    }

    public struct EnumDefinition: Codable, Equatable, Sendable {
        public let name: String
        /// Authored keys in runtime order, as used by the SDK.
        public var cases: [String] = []
    }
}

public struct RiveMetadataError: LocalizedError, Equatable, Sendable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
