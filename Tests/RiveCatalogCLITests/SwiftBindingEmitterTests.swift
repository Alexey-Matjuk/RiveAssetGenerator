import Foundation
import Testing
@testable import RiveMetadata
@testable import rive_catalog

struct SwiftBindingEmitterTests {
    @Test func typedAssetsAndNestedBindingKeysAreScopedAndDeterministic() throws {
        let json = """
        {
          "majorVersion": 7, "minorVersion": 0, "unknownObjectTypes": [],
          "artboards": [
            {"name": "Panel", "width": 320, "height": 240, "viewModelIndex": 0,
             "timelines": [], "stateMachines": [{"name": "Main"}]},
            {"name": "Other", "width": 640, "height": 360, "viewModelIndex": 1,
             "timelines": [], "stateMachines": [{"name": "Secondary"}]},
            {"name": "Unbound", "width": 10, "height": 10,
             "timelines": [], "stateMachines": []},
            {"name": "Global", "width": 10, "height": 10, "viewModelIndex": 2,
             "timelines": [], "stateMachines": []},
            {"name": "Invalid", "width": 10, "height": 10, "viewModelIndex": 99,
             "timelines": [], "stateMachines": []},
            {"name": "Ambiguous", "width": 10, "height": 10, "viewModelIndex": 3,
             "timelines": [], "stateMachines": []}
          ],
          "viewModels": [
            {"name": "Chest", "isGlobal": false,
             "instances": [{"name":"Closed", "index":0, "isDefault":true},
                           {"name":"Open", "index":1, "isDefault":false}],
             "properties": [
               {"name":"Progress", "type":"ViewModelPropertyNumber"},
               {"name":"Enabled", "type":"ViewModelPropertyBoolean"},
               {"name":"Label", "type":"ViewModelPropertyString"},
               {"name":"Tint", "type":"ViewModelPropertyColor"},
               {"name":"Mode", "type":"ViewModelPropertyEnumCustom", "enumIndex":0},
               {"name":"Nested", "type":"ViewModelPropertyViewModel", "viewModelIndex":1},
               {"name":"Trigger", "type":"ViewModelPropertyTrigger"}
             ]},
            {"name":"Detail", "isGlobal":false, "instances":[],
             "properties":[{"name":"Value", "type":"ViewModelPropertyNumber"}, {"name":"Child Fired", "type":"ViewModelPropertyTrigger"}]},
            {"name":"Theme", "isGlobal":true, "instances":[], "properties":[]},
            {"name":"Duplicate", "isGlobal":false, "instances":[], "properties":[]},
            {"name":"Duplicate", "isGlobal":false, "instances":[], "properties":[]}
          ],
          "enums":[{"name":"Modes","cases":["Off","On"]}]
        }
        """
        let metadata = try JSONDecoder().decode(RiveFileMetadata.self, from: Data(json.utf8))
        func entry(_ name: String) -> RiveCatalogEntry {
            .init(resource: name, identifier: name, metadata: metadata)
        }
        let source = SwiftEmitter.emit([entry("chest"), entry("other")], bundleMode: .module)
        #expect(source == SwiftEmitter.emit([entry("chest"), entry("other")], bundleMode: .module))
        let requiredFragments: [String] = [
            "extension RiveAssets.ChestAsset: RiveAssetBindableSelection",
            "extension RiveAssets.OtherAsset: RiveAssetBindableSelection",
            "public var `panel`: Artboard0",
            "public var `main`: Machine0",
            "public typealias Models = RiveAssets.ChestAsset.ModelSelection0",
            "public typealias Models = RiveAssets.ChestAsset.ModelSelection1",
            "public struct Artboard2: RiveAssetSelection",
            "public struct Artboard3: RiveAssetSelection",
            "public struct Artboard4: RiveAssetSelection",
            "public struct Artboard5: RiveAssetSelection",
            "public var `detail`: RiveModel<Model1Properties, Model1Instances>",
            "public var `chest`: RiveModel<Model0Properties, Model0Instances>",
            "public var `closed`: RivePreset",
            "hasDefault: true",
            "public var `progress`: RivePropertyKey<Float>",
            "public var `enabled`: RivePropertyKey<Bool>",
            "public var `label`: RivePropertyKey<String>",
            "public var `tint`: RivePropertyKey<RiveColor>",
            "public var `mode`: RivePropertyKey<Enum0>",
            "public var `nested`: Model1Properties",
            ".init(pathPrefix: path(\"Nested\") + \"/\")",
            "public var `trigger`: RiveTriggerKey { .trigger(path(\"Trigger\")) }",
            "public var `childFired`: RiveTriggerKey { .trigger(path(\"Child Fired\")) }",
            "case `on` = \"On\"",
            "__riveResourceBundle: Bundle { Bundle.module }",
            "bundle: __riveResourceBundle",
        ]
        let forbiddenFragments: [String] = [
            "public struct ModelSelection2",
            "public struct ModelSelection3",
            "public var `trigger`: RivePropertyKey",
            "public var `theme`: RiveModel",
            "public struct RiveAssetView: SwiftUI.View",
            "final class RiveAssetSession",
        ]
        for fragment in requiredFragments {
            #expect(source.contains(fragment))
        }
        for fragment in forbiddenFragments {
            #expect(!source.contains(fragment))
        }
    }
}

