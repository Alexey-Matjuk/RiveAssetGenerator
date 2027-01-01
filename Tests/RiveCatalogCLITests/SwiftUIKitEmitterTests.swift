import Foundation
import Testing
@testable import RiveMetadata
@testable import rive_catalog

struct SwiftUIKitEmitterTests {
    @Test func generatedCatalogDoesNotDuplicateSharedRenderer() {
        func entry(_ name: String) -> RiveCatalogEntry {
            .init(resource: name, identifier: name, metadata: .init(
                majorVersion: 7, minorVersion: 4,
                artboards: [.init(name: "Panel", width: 320, height: 540)],
                unknownObjectTypes: [], viewModels: []))
        }

        let source = SwiftEmitter.emit([entry("rating"), entry("other")], bundleMode: .module)
        #expect(!source.contains("RiveAssetUIView"))
        #expect(!source.contains("RiveAssetSession"))
        #expect(source.contains("public struct RatingAsset: RiveAssetFileSelection"))
        #expect(source.contains("__riveResourceBundle: Bundle { Bundle.module }"))
        #expect(!SwiftEmitter.emit([]).contains("RiveAssetUIView"))
    }

}
