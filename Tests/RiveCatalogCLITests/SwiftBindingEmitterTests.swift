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
             "timelines": [], "stateMachines": [{"name": "Main"}]}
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
             "properties":[{"name":"Value", "type":"ViewModelPropertyNumber"}]},
            {"name":"Theme", "isGlobal":true, "instances":[], "properties":[]}
          ],
          "enums":[{"name":"Modes","cases":["Off","On"]}]
        }
        """
        let metadata = try JSONDecoder().decode(RiveFileMetadata.self, from: Data(json.utf8))
        func entry(_ name: String) -> RiveCatalogEntry {
            .init(resource: name, identifier: name, metadata: metadata, includesMetadata: true)
        }
        let source = SwiftEmitter.emit([entry("chest"), entry("other")], bundleMode: .module)
        #expect(source == SwiftEmitter.emit([entry("chest"), entry("other")], bundleMode: .module))
        #expect(source.contains("public struct ChestAsset: RiveAssetSelection"))
        #expect(source.contains("public struct OtherAsset: RiveAssetSelection"))
        #expect(source.contains("public var `panel`: Artboard0"))
        #expect(source.contains("public var `main`: Machine0"))
        #expect(source.contains("public var `chest`: RiveModel<Model0Properties, Model0Instances>"))
        #expect(source.contains("public var `closed`: RivePreset"))
        #expect(source.contains("hasDefault: true"))
        #expect(source.contains("public var `progress`: RivePropertyKey<Float>"))
        #expect(source.contains("public var `enabled`: RivePropertyKey<Bool>"))
        #expect(source.contains("public var `label`: RivePropertyKey<String>"))
        #expect(source.contains("public var `tint`: RivePropertyKey<RiveRuntime.Color>"))
        #expect(source.contains("public var `mode`: RivePropertyKey<Enum0>"))
        #expect(source.contains("public var `nested`: Model1Properties"))
        #expect(source.contains(".init(pathPrefix: path(\"Nested\") + \"/\")"))
        #expect(!source.contains("public var `trigger`: RivePropertyKey"))
        #expect(!source.contains("public var `theme`: RiveModel"))
        #expect(source.contains("case `on` = \"On\""))
        #expect(source.contains("customBundle ?? Bundle.module"))
        #expect(source.contains("try RiveRuntime.Source.local(.`chest`)"))
        #expect(source.contains("public struct RiveAssetView: SwiftUI.View"))
    }
}
