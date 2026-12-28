import Foundation
import Testing
@testable import RiveMetadata

struct MetadataTests {
    @Test func unrelatedMultipleArtboardsAndMachines() throws {
        var fixture = Fixture()
        fixture.artboard("North Gate", width: 320, height: 640)
        fixture.timeline("Open \"now\"", fps: 30, frames: 90, loop: 2, work: 15...75)
        fixture.timeline("Close", fps: 60, frames: 30, loop: 0)
        fixture.machine("UI machine")
        fixture.machine("Other machine")
        fixture.artboard("第二画板", width: 450, height: 300)
        fixture.timeline("Idle", fps: 24, frames: 72, loop: 1)
        let metadata = try RiveMetadataReader().read(fixture.data)
        #expect(metadata.artboards.map(\.name) == ["North Gate", "第二画板"])
        #expect(metadata.artboards[0].width == 320 && metadata.artboards[1].height == 300)
        #expect(metadata.artboards[0].stateMachines.map(\.name) == ["UI machine", "Other machine"])
        #expect(metadata.artboards[0].timelines[0].loopMode == .pingPong)
        #expect(metadata.artboards[0].timelines[0].workStart == 15)
        #expect(metadata.artboards[0].timelines[0].duration == 2)
        #expect(metadata.artboards[1].timelines[0].duration == 3)
    }

    @Test func artboardDimensionsAreRequiredAndZeroIsValid() throws {
        let reader = try RiveMetadataReader()
        var empty = Fixture()
        #expect(throws: RiveMetadataError.self) { try reader.read(empty.data) }
        empty.artboard("Zero", width: 0, height: 0)
        let zero = try #require(reader.read(empty.data).artboards.first)
        #expect(zero.width == 0 && zero.height == 0)
        for invalid in [Float(-1), Float.infinity, Float.nan] {
            var fixture = Fixture()
            fixture.artboard("Invalid", width: invalid, height: 2)
            #expect(throws: RiveMetadataError.self) { try reader.read(fixture.data) }
        }
        // The native bridge always emits both runtime dimensions. Reject a
        // malformed ABI row instead of substituting an invented zero size.
        let missingHeight = try JSONDecoder().decode(MetadataRow.self,
            from: Data(#"{"kind":"artboard","name":"Missing","width":10}"#.utf8))
        #expect(throws: RiveMetadataError.self) {
            try MetadataCollector().collect([missingHeight], major: 7, minor: 4, unknown: [])
        }
    }

    @Test func safelySkippedUnknownObjectAndExplicitInvalidEncoding() throws {
        var fixture = Fixture(unknownProperty: 9999)
        fixture.artboard("Panel", width: 10, height: 20)
        fixture.object(9998, [(9999, .text("unknown bytes"))])
        fixture.timeline("Blink", fps: 30, frames: 30, loop: 1)
        let metadata = try RiveMetadataReader().read(fixture.data)
        #expect(metadata.unknownObjectTypes == [9998])
        #expect(metadata.artboards[0].timelines.map(\.name) == ["Blink"])
        var invalid = Fixture()
        invalid.artboard("Panel", width: 10, height: 20)
        invalid.object(9998, [(9999, .text("no header type"))])
        #expect(throws: RiveMetadataError.self) { try RiveMetadataReader().read(invalid.data) }
        #expect(throws: RiveMetadataError.self) { try RiveMetadataReader().read(fixture.data.dropLast(3)) }
    }

    @Test func inventoriesOnlyDirectNumericEqualityRoutes() throws {
        var fixture = Fixture()
        fixture.artboard("Panel", width: 10, height: 20)
        fixture.timeline("Move", fps: 24, frames: 24, loop: 0)
        fixture.machine("Main")
        fixture.object(57, [(138, .text("input layer"))])
        fixture.object(63, []) // entry state id 0
        fixture.object(62, []) // any state id 1
        fixture.object(65, [(151, .int(3))])
        fixture.object(482, [(650, .int(0))]) // equality
        fixture.object(484, [(652, .number(17))])
        fixture.object(65, [(151, .int(3))])
        fixture.object(482, [(650, .int(2))]) // non-equality threshold
        fixture.object(484, [(652, .number(20))])
        fixture.object(64, []) // exit state id 2
        fixture.object(61, [(149, .int(0))]) // animation state id 3
        fixture.machine("Second machine")
        let metadata = try RiveMetadataReader().read(fixture.data)
        let routes = metadata.artboards[0].stateMachines[0].numericRoutes
        #expect(routes.map(\.value) == [17])
        #expect(routes.first?.timelineIndex == 0)
        #expect(routes.first?.layer == "input layer")
        #expect(routes.first?.numberPropertyName == nil)
        #expect(routes.first?.triggerPropertyNames == [])
    }

    @Test func resolvesOnlyDirectUnambiguousNamedBindingsAndPreservesRawPaths() throws {
        var fixture = Fixture()
        fixture.object(435, [(557, .text("Controls"))])
        fixture.object(431, [(557, .text("level"))]) // 0
        fixture.object(502, [(557, .text("apply"))]) // 1
        fixture.object(431, [(557, .text("duplicate"))]) // 2
        fixture.object(502, [(557, .text("duplicate"))]) // 3
        fixture.object(431, [(557, .text("nested/name"))]) // 4
        fixture.object(431, [(557, .text(""))]) // 5
        fixture.object(435, [(557, .text("Other model"))])
        fixture.object(431, [(557, .text("other"))])
        fixture.object(1, [(4, .text("Panel")), (7, .number(10)), (8, .number(20)), (583, .int(0))])
        fixture.timeline("Animate", fps: 24, frames: 24, loop: 0)
        fixture.machine("Main")
        fixture.object(57, [(138, .text("Layer"))])
        fixture.object(63, [])
        fixture.object(62, [])
        let invalidPaths: [[UInt8]] = [[0, 99], [1, 0], [0, 0, 1], [0, 1], [0, 2], [0, 4], [0, 5]]
        let paths = [[UInt8]([0, 0])] + invalidPaths + [[0, 0]]
        for (index, path) in paths.enumerated() {
            fixture.object(65, [(151, .int(3))])
            fixture.object(482, [(650, .int(0))])
            fixture.object(473, [])
            fixture.object(447, [(586, .int(636)), (587, .int(index == paths.count - 1 ? 16 : 0)), (588, .bytes(path))])
            fixture.object(479, [])
            fixture.object(484, [(652, .number(Float(index)))])
            // A valid trigger and an invalid/nested trigger preserve alignment.
            for triggerPath: [UInt8] in [[0, 1], [0, 1, 0]] {
                fixture.object(482, [(650, .int(1))])
                fixture.object(503, [])
                fixture.object(447, [(586, .int(686)), (588, .bytes(triggerPath))])
                fixture.object(479, [])
                fixture.object(505, [])
            }
        }
        fixture.object(64, [])
        fixture.object(61, [(149, .int(0))])
        let metadata = try RiveMetadataReader().read(fixture.data)
        let routes = metadata.artboards[0].stateMachines[0].numericRoutes
        #expect(routes.count == paths.count)
        #expect(routes.map(\.numberBindingPath) == paths.map { $0.map(Int.init) })
        #expect(routes.allSatisfy { $0.triggerBindingPaths == [[0, 1], [0, 1, 0]] })
        // JSON is the shared Swift/Kotlin contract.
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(routes)) as? [[String: Any]])
        #expect(json[0]["numberPropertyName"] as? String == "level")
        #expect(json.dropFirst().allSatisfy { $0["numberPropertyName"] == nil })
        let triggers = try #require(json.first?["triggerPropertyNames"] as? [Any])
        #expect(triggers.count == 2)
        #expect(triggers[0] as? String == "apply")
        #expect(triggers[1] is NSNull)
    }

    @Test func bindingObserverPreservesFullWidthAndAuthoredPresence() throws {
        func routedFixture(path: [UInt8], converter: Int? = nil) -> Fixture {
            var fixture = Fixture()
            fixture.object(435, [(557, .text("Controls"))])
            fixture.object(431, [(557, .text("level"))])
            fixture.object(1, [(4, .text("Panel")), (7, .number(10)), (8, .number(20)), (583, .int(0))])
            fixture.timeline("Move", fps: 24, frames: 24, loop: 0)
            fixture.machine("Main")
            fixture.object(57, [(138, .text("Layer"))])
            fixture.object(63, [])
            fixture.object(62, [])
            fixture.object(65, [(151, .int(3))])
            fixture.object(482, [(650, .int(0))])
            fixture.object(473, [])
            var fields: [(Int, Fixture.Field)] = [(586, .int(636)), (588, .bytes(path))]
            if let converter { fields.append((660, .int(converter))) }
            fixture.object(447, fields)
            fixture.object(479, [])
            fixture.object(484, [(652, .number(17))])
            fixture.object(64, [])
            fixture.object(61, [(149, .int(0))])
            return fixture
        }
        let reader = try RiveMetadataReader()
        func route(_ fixture: Fixture) throws -> RiveFileMetadata.NumericRoute {
            try #require(reader.read(fixture.data).artboards.first?.stateMachines.first?.numericRoutes.first)
        }
        let valid = try route(routedFixture(path: [0, 0]))
        #expect(valid.numberPropertyName == "level")
        // Runtime's internal path IDs are uint32_t. Catalog inventory must
        // not truncate an authored 64-bit index to a different named property.
        let wide = try route(routedFixture(path: [0, 0x80, 0x80, 0x80, 0x80, 0x10]))
        #expect(wide.numberBindingPath == [0, 4_294_967_296])
        #expect(wide.numberPropertyName == nil)
        let explicitlyEmpty = try route(routedFixture(path: []))
        #expect(explicitlyEmpty.numberBindingPath == [])
        #expect(explicitlyEmpty.numberPropertyName == nil)
        let explicitConverter = try route(routedFixture(path: [0, 0], converter: Int(UInt32.max)))
        #expect(explicitConverter.numberBindingPath == [0, 0])
        #expect(explicitConverter.numberPropertyName == nil)
        // A malformed final varint used to collapse to 0 in the runtime's
        // internal path vector, falsely naming "level". Reject it instead.
        #expect(throws: RiveMetadataError.self) {
            try reader.read(routedFixture(path: [0, 0x80]).data)
        }
    }

    @Test func officialUnsetWorkAreaAndStateIDsAreNotGuessed() throws {
        let reader = try RiveMetadataReader()
        var workArea = Fixture()
        workArea.artboard("Panel", width: 10, height: 20)
        workArea.object(31, [(55, .text("Move")), (56, .int(24)), (57, .int(48)),
                             (60, .int(Int(UInt32.max))), (61, .int(Int(UInt32.max))), (62, .int(1))])
        let timeline = try #require(reader.read(workArea.data).artboards.first?.timelines.first)
        #expect(timeline.workStart == 0 && timeline.workEnd == 48 && timeline.duration == 2)

        var invalidWorkArea = Fixture()
        invalidWorkArea.artboard("Panel", width: 10, height: 20)
        invalidWorkArea.object(31, [(55, .text("Move")), (57, .int(48)),
                                    (60, .int(Int(UInt32.max) + 1)), (62, .int(1))])
        #expect(throws: RiveMetadataError.self) { try reader.read(invalidWorkArea.data) }

        func machineWithUnsetIDs(missingTimeline: Bool) -> Fixture {
            var fixture = Fixture()
            fixture.artboard("Panel", width: 10, height: 20)
            fixture.timeline("Move", fps: 24, frames: 24, loop: 0)
            fixture.machine("Main")
            fixture.object(57, [(138, .text("Layer"))])
            // Animation state at index zero, so the omitted transition target
            // must not be guessed to mean this state.
            fixture.object(61, missingTimeline ? [] : [(149, .int(0))])
            fixture.object(63, [])
            fixture.object(65, missingTimeline ? [(151, .int(0))] : [])
            fixture.object(482, [(650, .int(0))])
            fixture.object(484, [(652, .number(17))])
            return fixture
        }
        let absentDestination = try reader.read(machineWithUnsetIDs(missingTimeline: false).data)
        #expect(absentDestination.artboards[0].stateMachines[0].numericRoutes.isEmpty)
        let absentTimeline = try reader.read(machineWithUnsetIDs(missingTimeline: true).data)
        #expect(absentTimeline.artboards[0].stateMachines[0].numericRoutes.isEmpty)

        var invalidTimeline = Fixture()
        invalidTimeline.artboard("Panel", width: 10, height: 20)
        invalidTimeline.timeline("Move", fps: 24, frames: 24, loop: 0)
        invalidTimeline.machine("Main")
        invalidTimeline.object(57, [(138, .text("Layer"))])
        invalidTimeline.object(61, [(149, .int(99))])
        invalidTimeline.object(63, [])
        invalidTimeline.object(65, [(151, .int(0))])
        invalidTimeline.object(482, [(650, .int(0))])
        invalidTimeline.object(484, [(652, .number(17))])
        #expect(throws: RiveMetadataError.self) { try reader.read(invalidTimeline.data) }
    }

    @Test func rejectsDuplicateAuthoredFieldsAndHeaderProperties() throws {
        let reader = try RiveMetadataReader()
        var duplicateProperty = Fixture()
        duplicateProperty.object(1, [(4, .text("Panel")), (7, .number(10)), (7, .number(20)), (8, .number(20))])
        #expect(throws: RiveMetadataError.self) { try reader.read(duplicateProperty.data) }

        var ordinary = Fixture()
        ordinary.artboard("Panel", width: 10, height: 20)
        // Two identical property keys (9999) in the header ToC.
        var duplicateHeader = Data([82, 73, 86, 69, 7, 4, 0, 0x8f, 0x4e, 0x8f, 0x4e, 0, 5, 0, 0, 0])
        duplicateHeader.append(ordinary.data.dropFirst(8))
        #expect(throws: RiveMetadataError.self) { try reader.read(duplicateHeader) }

        var wrongMajor = ordinary.data
        wrongMajor[4] = 6
        #expect(throws: RiveMetadataError.self) { try reader.read(wrongMajor) }
        var invalidName = Fixture()
        invalidName.object(1, [(4, .bytes([0xff])), (7, .number(10)), (8, .number(20))])
        #expect(throws: RiveMetadataError.self) { try reader.read(invalidName.data) }
    }

    @Test func configurationRejectsUnknownKeysAndExplicitNullValues() throws {
        let decoder = JSONDecoder()
        for json in [
            #"{"resourceDirectories":["Resources"]}"#,
            #"{"paths":["Resources"]}"#,
            #"{"paths":null}"#,
            #"{"assets":{"hello":{"identifier":"world"}}}"#,
            #"{"phases":{}}"#,
            #"{"unexpected":true}"#,
        ] {
            #expect(throws: RiveMetadataError.self) {
                try decoder.decode(RiveCatalogConfiguration.self, from: Data(json.utf8))
            }
        }
        for json in [#"{"aliases":null}"#, #"{"includeMetadata":null}"#] {
            #expect(throws: DecodingError.self) {
                try decoder.decode(RiveCatalogConfiguration.self, from: Data(json.utf8))
            }
        }
    }

    @Test func configurationAllowsAliasesOnlyOrEmptyJSON() throws {
        let decoder = JSONDecoder()
        let empty = try decoder.decode(RiveCatalogConfiguration.self, from: Data("{}".utf8))
        #expect(empty == .init())
        let aliases = try decoder.decode(RiveCatalogConfiguration.self, from: Data(#"{"aliases":{"panel":"welcome"}}"#.utf8))
        #expect(aliases == .init(aliases: ["panel": "welcome"]))
    }

    @Test func simpleConfigurationEmitsCoreAndOptInMetadata() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var fixture = Fixture()
        fixture.artboard("Panel", width: 10, height: 20)
        fixture.timeline("Open", fps: 24, frames: 48, loop: 1)
        fixture.machine("Main")
        let files = try ["opening_panel.riv", "welcome-panel.riv"].map { name in
            let url = directory.appendingPathComponent(name); try fixture.data.write(to: url); return url
        }
        let builder = try RiveCatalogBuilder()
        let decoder = JSONDecoder()
        let core = try builder.build(files: files)
        #expect(core[0].metadata.artboards[0].name == "Panel")
        #expect(core[0].metadata.artboards[0].width == 10)
        #expect(core[0].metadata.artboards[0].stateMachines.map(\.name) == ["Main"])
        #expect(core[0].metadata.artboards[0].timelines.isEmpty)
        let coreJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(core)) as? [[String: Any]])
        #expect(coreJSON[0]["includesMetadata"] as? Bool == false)

        let custom = try decoder.decode(RiveCatalogConfiguration.self,
            from: Data(#"{"aliases":{"opening_panel":"welcomePanel"},"includeMetadata":true}"#.utf8))
        let full = try builder.build(files: files, configuration: custom)
        #expect(full[0].identifier == "welcomePanel")
        #expect(full[1].identifier == "welcomePanel_2")
        #expect(full[0].metadata.artboards[0].timelines.first?.duration == 2)
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(custom)) as? [String: Any])
        #expect(json["aliases"] as? [String: String] == ["opening_panel": "welcomePanel"])
        #expect(json["includeMetadata"] as? Bool == true)

        #expect(Set(json.keys) == ["aliases", "includeMetadata"])
        #expect(Set(coreJSON[0].keys) == ["resource", "identifier", "metadata", "includesMetadata"])
        #expect(full.allSatisfy { $0.includesMetadata })
        let aliasOnly = try builder.build(files: files, configuration: .init(aliases: ["opening_panel": "customPanel"]))
        #expect(aliasOnly[0].identifier == "customPanel")
        #expect(aliasOnly.allSatisfy { !$0.includesMetadata && $0.metadata.artboards[0].timelines.isEmpty })
    }

    @Test func aliasesRejectDuplicateMissingAndReservedNames() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var fixture = Fixture(); fixture.artboard("Panel", width: 10, height: 20)
        let files = try ["one.riv", "two.riv"].map { name in
            let url = directory.appendingPathComponent(name); try fixture.data.write(to: url); return url
        }
        let decoder = JSONDecoder(), builder = try RiveCatalogBuilder()
        for json in [
            #"{"aliases":{"one":"panel","two":"panel"}}"#,
            #"{"aliases":{"missing":"panel"}}"#,
            #"{"aliases":{"one":"Metadata"}}"#,
        ] {
            let config = try decoder.decode(RiveCatalogConfiguration.self, from: Data(json.utf8))
            #expect(throws: RiveMetadataError.self) { try builder.build(files: files, configuration: config) }
        }
    }

    @Test func resourceIdentifierCollisionsAndMissingConfiguredFiles() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var fixture = Fixture(); fixture.artboard("Panel", width: 10, height: 20)
        let names = ["2 hello.riv", "a-b.riv", "a b.riv", "雪.riv", "all-cases.riv", "metadata.riv", "size.riv", "raw-value.riv", "class.riv", "_.riv"]
        let files = try names.map { name in
            let url = directory.appendingPathComponent(name); try fixture.data.write(to: url); return url
        }
        let builder = try RiveCatalogBuilder()
        let catalog = try builder.build(files: files)
        #expect(try builder.build(files: files.reversed()) == catalog)
        #expect(Set(catalog.map(\.identifier)).count == names.count)
        #expect(catalog.contains { $0.resource == "2 hello" && $0.identifier == "asset2Hello" })
        #expect(catalog.contains { $0.resource == "雪" })
        #expect(catalog.contains { $0.resource == "all-cases" && $0.identifier == "allCasesAsset" })
        #expect(catalog.contains { $0.resource == "metadata" && $0.identifier == "metadataAsset" })
        #expect(catalog.contains { $0.resource == "size" && $0.identifier == "sizeAsset" })
        #expect(catalog.contains { $0.resource == "raw-value" && $0.identifier == "rawValueAsset" })
        for reserved in ["_", "metadata", "size", "allCases", "__riveMetadata_1"] {
            #expect(throws: RiveMetadataError.self) {
                try builder.build(files: files, configuration: .init(aliases: ["class": reserved]))
            }
        }
        #expect(throws: RiveMetadataError.self) { try builder.build(files: files + [files[0]]) }
        #expect(throws: RiveMetadataError.self) {
            try builder.build(files: files, configuration: .init(aliases: ["missing": "example"]))
        }
    }
}

private struct Fixture {
    enum Field { case int(Int), number(Float), text(String), bytes([UInt8]) }
    var data = Data([82, 73, 86, 69, 7, 4, 0])

    init(unknownProperty: Int? = nil) {
        if let key = unknownProperty { uint(key); uint(0); data.append(contentsOf: [1, 0, 0, 0]) }
        else { uint(0) }
        object(23, [])
    }

    mutating func artboard(_ name: String, width: Float, height: Float) {
        object(1, [(4, .text(name)), (7, .number(width)), (8, .number(height))])
    }
    mutating func timeline(_ name: String, fps: Int, frames: Int, loop: Int, work: ClosedRange<Int>? = nil) {
        var fields: [(Int, Field)] = [(55, .text(name)), (56, .int(fps)), (57, .int(frames)), (59, .int(loop))]
        if let work { fields += [(60, .int(work.lowerBound)), (61, .int(work.upperBound)), (62, .int(1))] }
        object(31, fields)
    }
    mutating func machine(_ name: String) { object(53, [(55, .text(name))]) }

    mutating func object(_ type: Int, _ fields: [(Int, Field)]) {
        uint(type)
        for (key, value) in fields {
            uint(key)
            switch value {
            case let .int(value): uint(value)
            case let .number(value):
                var bits = value.bitPattern.littleEndian
                withUnsafeBytes(of: &bits) { data.append(contentsOf: $0) }
            case let .text(value):
                let bytes = Data(value.utf8); uint(bytes.count); data.append(bytes)
            case let .bytes(value):
                uint(value.count); data.append(contentsOf: value)
            }
        }
        uint(0)
    }

    private mutating func uint(_ value: Int) {
        var value = value
        while value >= 128 { data.append(UInt8(value & 127 | 128)); value >>= 7 }
        data.append(UInt8(value))
    }
}
