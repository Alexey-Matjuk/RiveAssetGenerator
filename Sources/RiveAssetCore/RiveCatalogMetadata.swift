import Foundation

public struct RiveCatalogMetadata: Sendable {
    public struct Timeline: Sendable {
        public let name: String
        public let frames: Int
        public let fps: Int
        public let speed: Double
        public let loopMode: Int
        public let workStart: Int?
        public let workEnd: Int?
        public let duration: Double
        public init(name: String, frames: Int, fps: Int, speed: Double, loopMode: Int,
                    workStart: Int?, workEnd: Int?, duration: Double) {
            self.name = name; self.frames = frames; self.fps = fps; self.speed = speed
            self.loopMode = loopMode; self.workStart = workStart; self.workEnd = workEnd
            self.duration = duration
        }
    }

    public struct Artboard: Sendable {
        public let name: String
        public let size: CGSize
        public let timelines: [Timeline]
        public let viewModelIndex: Int?
        public let machines: [StateMachine]
        public var stateMachines: [String] { machines.map(\.name) }
        public init(name: String, size: CGSize, timelines: [Timeline],
                    viewModelIndex: Int?, machines: [StateMachine]) {
            self.name = name; self.size = size; self.timelines = timelines
            self.viewModelIndex = viewModelIndex; self.machines = machines
        }
    }

    public struct StateMachine: Sendable {
        public let name: String
        public init(name: String) { self.name = name }
    }

    public struct ViewModel: Sendable {
        public let name: String
        public let properties: [Property]
        public let instances: [Instance]
        public let isGlobal: Bool
        public init(name: String, properties: [Property], instances: [Instance] = [], isGlobal: Bool = false) {
            self.name = name; self.properties = properties; self.instances = instances; self.isGlobal = isGlobal
        }
        public struct Instance: Sendable {
            public let name: String
            public let index: Int
            public let isDefault: Bool
            public init(name: String, index: Int, isDefault: Bool) {
                self.name = name; self.index = index; self.isDefault = isDefault
            }
        }
    }

    public struct Property: Sendable {
        public let name: String
        public let type: String
        public let viewModelIndex: Int?
        public let enumIndex: Int?
        public init(name: String, type: String, viewModelIndex: Int? = nil, enumIndex: Int? = nil) {
            self.name = name; self.type = type; self.viewModelIndex = viewModelIndex; self.enumIndex = enumIndex
        }
    }

    public struct EnumDefinition: Sendable {
        public let name: String
        public let cases: [String]
        public init(name: String, cases: [String]) { self.name = name; self.cases = cases }
    }

    public let artboards: [Artboard]
    public let viewModels: [ViewModel]
    public let enums: [EnumDefinition]
    public init(artboards: [Artboard], viewModels: [ViewModel], enums: [EnumDefinition]) {
        self.artboards = artboards; self.viewModels = viewModels; self.enums = enums
    }
}
