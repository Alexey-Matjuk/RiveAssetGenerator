import Foundation
import Testing
@testable import RiveMetadata
@testable import rive_catalog

struct SwiftUIKitEmitterTests {
    @Test func generatedUIKitFacadeOccursOnceForAnyNumberOfAssets() {
        func entry(_ name: String) -> RiveCatalogEntry {
            .init(resource: name, identifier: name, metadata: .init(
                majorVersion: 7, minorVersion: 4,
                artboards: [.init(name: "Panel", width: 320, height: 540)],
                unknownObjectTypes: [], viewModels: []),
                includesMetadata: false)
        }

        let source = SwiftEmitter.emit([entry("rating"), entry("other")], bundleMode: .module)
        #expect(source.components(separatedBy: "public final class RiveAssetUIView: UIView").count == 2)
        #expect(source.contains("public struct RatingAsset: RiveAssetSelection"))
        #expect(source.contains("customBundle ?? Bundle.module"))
        #expect(!SwiftEmitter.emit([]).contains("RiveAssetUIView"))
    }

    @Test func generatedUIKitAdapterUsesNativeViewAndOneSharedSession() {
        let source = SwiftUIKitEmitter.source
        #expect(source.contains("#if canImport(UIKit) && canImport(RiveRuntime)"))
        #expect(source.contains("public final class RiveAssetUIView: UIView"))
        #expect(source.contains("private let session = RiveAssetSession()"))
        #expect(source.contains("private var renderer: RiveUIView?"))
        #expect(source.contains("RiveUIView(rive: rive, delegate: self, isPaused: isPaused)"))
        #expect(source.contains("session.update("))
        #expect(source.contains("session.cancel()"))
        #expect(source.contains("guard renderer?.rive !== rive else { return }"))
        #expect(source.contains("renderer.delegate = nil"))
        #expect(source.contains("renderer.removeFromSuperview()"))
        #expect(!source.contains("UIObservationTrackingEnabled"))
        #expect(!source.contains("ViewModelInstance"))
    }
}
