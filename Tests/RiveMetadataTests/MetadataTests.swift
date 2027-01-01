import Foundation
import Testing
@testable import RiveMetadata

struct MetadataTests {
    private func expectValues<Element, Value: Equatable>(
        _ elements: [Element],
        _ keyPath: KeyPath<Element, Value>,
        equalTo expected: [Value],
        sourceLocation: SourceLocation = #_sourceLocation
    ) {
        let actual = elements.map { $0[keyPath: keyPath] }
        #expect(actual == expected, sourceLocation: sourceLocation)
    }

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
        expectArtboardsAndMachines(metadata)
        expectTimelines(metadata)
    }

    private func expectArtboardsAndMachines(_ metadata: RiveFileMetadata) {
        expectValues(metadata.artboards, \.name, equalTo: ["North Gate", "第二画板"])
        let northWidth: Double = metadata.artboards[0].width
        let southHeight: Double = metadata.artboards[1].height
        #expect(northWidth == 320 && southHeight == 300)
        expectValues(metadata.artboards[0].stateMachines, \.name, equalTo: ["UI machine", "Other machine"])
    }

    private func expectTimelines(_ metadata: RiveFileMetadata) {
        #expect(metadata.artboards[0].timelines[0].loopMode == .pingPong)
        #expect(metadata.artboards[0].timelines[0].workStart == 15)
        #expect(metadata.artboards[0].timelines[0].duration == 2)
        #expect(metadata.artboards[1].timelines[0].duration == 3)
        #expect(metadata.artboards[1].stateMachines.isEmpty) // No synthesized default machine.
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
        expectValues(metadata.artboards[0].timelines, \.name, equalTo: ["Blink"])
        var invalid = Fixture()
        invalid.artboard("Panel", width: 10, height: 20)
        invalid.object(9998, [(9999, .text("no header type"))])
        #expect(throws: RiveMetadataError.self) { try RiveMetadataReader().read(invalid.data) }
        #expect(throws: RiveMetadataError.self) { try RiveMetadataReader().read(fixture.data.dropLast(3)) }
    }

    @Test func stockViewModelInventoryDoesNotInterpretBindingPaths() throws {
        let reader = try RiveMetadataReader()
        let ordinary = try reader.read(stockBindingFixture(path: [0, 0]).data)
        expectStockBindingInventory(ordinary)
        // The stock typed reader owns binding decoding. These internal paths
        // (wide, empty, converter and malformed inner varint) are not catalog
        // metadata and must not produce guessed names or commands.
        for path in [[UInt8]([0, 0x80, 0x80, 0x80, 0x80, 0x10]), [], [0, 0x80]] {
            #expect(try reader.read(stockBindingFixture(path: path).data) == ordinary)
        }
        #expect(try reader.read(stockBindingFixture(path: [0, 0], converter: Int(UInt32.max)).data) == ordinary)
        let machineJSON = try #require(JSONSerialization.jsonObject(
            with: JSONEncoder().encode(ordinary.artboards[0].stateMachines[0])) as? [String: Any])
        #expect(Set(machineJSON.keys) == ["name"])
    }

    private func expectStockBindingInventory(_ metadata: RiveFileMetadata) {
        #expect(metadata.artboards[0].viewModelIndex == 0)
        expectValues(metadata.artboards[0].stateMachines, \.name, equalTo: ["Main"])
        expectValues(metadata.viewModels, \.name, equalTo: ["Controls"])
        expectValues(metadata.viewModels[0].properties, \.name, equalTo: ["level", "apply"])
        expectValues(metadata.viewModels[0].properties, \.type, equalTo: ["ViewModelPropertyNumber", "ViewModelPropertyTrigger"])
    }

    private func stockBindingFixture(path: [UInt8], converter: Int? = nil) -> Fixture {
        var f = Fixture()
        f.object(435, [(557, .text("Controls"))])
        f.object(431, [(557, .text("level"))])
        f.object(502, [(557, .text("apply"))])
        f.object(1, [(4, .text("Panel")), (7, .number(10)), (8, .number(20)), (583, .int(0))])
        f.timeline("Animate", fps: 24, frames: 24, loop: 0)
        f.machine("Main")
        f.object(57, [(138, .text("Layer"))])
        f.object(63, [])
        f.object(62, [])
        f.object(65, [(151, .int(3))])
        f.object(482, [(650, .int(0))])
        f.object(473, [])
        var fields: [(Int, Fixture.Field)] = [(586, .int(636)), (588, .bytes(path))]
        if let converter { fields.append((660, .int(converter))) }
        f.object(447, fields)
        f.object(479, [])
        f.object(484, [(652, .number(17))])
        f.object(64, [])
        f.object(61, [(149, .int(0))])
        return f
    }

    @Test func bindingMetadataUsesRuntimeModelIDsAndFileLevelPresets() throws {
        let metadata = try RiveMetadataReader().read(bindingMetadataFixture().data)
        expectModelInventory(metadata)
        expectChestPropertyReferences(metadata.viewModels[0].properties)
        expectFileLevelPresets(metadata)
        expectEnumInventory(metadata)
        let encoded = try JSONEncoder().encode(metadata)
        #expect(try JSONDecoder().decode(RiveFileMetadata.self, from: encoded) == metadata)
    }

    private func bindingMetadataFixture() -> Fixture {
        var fixture = Fixture()
        // A bare DataEnum occupies a runtime enum ID even if no custom
        // values are available. The following custom enum must remain ID 1.
        fixture.object(510, [])
        fixture.object(438, [(572, .text("Appearance"))])
        fixture.object(445, [(578, .text("Light")), (579, .text("Light label"))])
        fixture.object(445, [(578, .text("Dark")), (579, .text("Dark label"))])
        fixture.object(435, [(557, .text("Chest"))])
        fixture.object(431, [(557, .text("Progress"))])
        fixture.object(436, [(557, .text("Child")), (565, .int(1))])
        fixture.object(439, [(557, .text("Mode")), (574, .int(1))])
        fixture.object(435, [(557, .text("Details"))])
        fixture.object(443, [(557, .text("Label"))])
        fixture.object(435, [(557, .text("Theme")), (981, .int(2))])
        // File-level instances are grouped by their explicit owner, not
        // the most recently declared ViewModel.
        fixture.object(437, [(4, .text("Closed")), (566, .int(0))])
        fixture.object(437, [(4, .text("Dark theme")), (566, .int(2))])
        fixture.object(437, [(4, .text("Open")), (566, .int(0))])
        fixture.object(1, [(4, .text("Panel")), (7, .number(320)), (8, .number(540)), (583, .int(0))])
        fixture.machine("Main")
        // Embedded artboard instances are not returned by the SDK's named
        // ViewModel instance list and cannot become named presets.
        fixture.object(437, [(4, .text("Local")), (566, .int(1))])
        return fixture
    }

    private func expectModelInventory(_ metadata: RiveFileMetadata) {
        expectValues(metadata.viewModels, \.name, equalTo: ["Chest", "Details", "Theme"])
        #expect(metadata.artboards[0].viewModelIndex == 0)
        expectValues(metadata.viewModels, \.isGlobal, equalTo: [false, false, true])
    }

    private func expectChestPropertyReferences(_ properties: [RiveFileMetadata.ViewModel.Property]) {
        expectValues(properties, \.name, equalTo: ["Progress", "Child", "Mode"])
        let progress = properties[0]
        #expect(progress.viewModelIndex == nil && progress.enumIndex == nil)
        let childModelIndex: Int? = properties[1].viewModelIndex
        let modeEnumIndex: Int? = properties[2].enumIndex
        #expect(childModelIndex == 1)
        #expect(modeEnumIndex == 1)
    }

    private func expectFileLevelPresets(_ metadata: RiveFileMetadata) {
        let chest = metadata.viewModels[0]
        let chestPresets: [RiveFileMetadata.ViewModel.Instance] = [
            .init(name: "Closed", index: 0, isDefault: true),
            .init(name: "Open", index: 1, isDefault: false),
        ]
        let themePresets: [RiveFileMetadata.ViewModel.Instance] = [
            .init(name: "Dark theme", index: 0, isDefault: true),
        ]
        #expect(chest.instances == chestPresets)
        #expect(metadata.viewModels[1].instances.isEmpty)
        #expect(metadata.viewModels[2].instances == themePresets)
    }

    private func expectEnumInventory(_ metadata: RiveFileMetadata) {
        expectValues(metadata.enums, \.name, equalTo: ["", "Appearance"])
        #expect(metadata.enums[0].cases.isEmpty)
        #expect(metadata.enums[1].cases == ["Light", "Dark"])
    }

    private static let currentCatalogJSON = #"""
        {"majorVersion":7,"minorVersion":4,"artboards":[{"name":"Panel","width":10,"height":20,
        "timelines":[{"name":"Idle","frames":24,"fps":24,"speed":1,"loopMode":0,"duration":1}],
        "stateMachines":[]}],"unknownObjectTypes":[],"viewModels":[{"name":"Controls",
        "properties":[{"name":"progress","type":"ViewModelPropertyNumber"}],
        "instances":[],"isGlobal":false}],"enums":[]}
        """#

    @Test func currentCatalogJSONDecodesEmptyInventoryAndOptionalReferences() throws {
        let json = Data(Self.currentCatalogJSON.utf8)
        let metadata = try JSONDecoder().decode(RiveFileMetadata.self, from: json)
        #expect(metadata.enums.isEmpty)
        expectEmptyBindingInventory(metadata.viewModels[0])
        expectOptionalArtboardFields(metadata.artboards[0])
    }

    private func expectEmptyBindingInventory(_ model: RiveFileMetadata.ViewModel) {
        #expect(model.instances.isEmpty)
        #expect(!model.isGlobal)
        let property = model.properties[0]
        #expect(property.viewModelIndex == nil)
        #expect(property.enumIndex == nil)
    }

    private func expectOptionalArtboardFields(_ board: RiveFileMetadata.Artboard) {
        #expect(board.viewModelIndex == nil)
        let timeline = board.timelines[0]
        #expect(timeline.workStart == nil)
        #expect(timeline.workEnd == nil)
    }

    @Test(arguments: [#","enums":[]"#, #""instances":[],"#, #","isGlobal":false"#])
    func catalogJSONRejectsMissingBindingInventory(field: String) {
        let json = Self.currentCatalogJSON.replacingOccurrences(of: field, with: "")
        let data = Data(json.utf8)
        #expect(throws: DecodingError.self) {
            try JSONDecoder().decode(RiveFileMetadata.self, from: data)
        }
    }

    @Test func officialUnsetWorkAreaDefaults() throws {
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

    }

    @Test func usesStockDuplicateSemanticsAndRejectsInvalidVersionAndNames() throws {
        let reader = try RiveMetadataReader()
        var duplicateProperty = Fixture()
        duplicateProperty.object(1, [(4, .text("Panel")), (7, .number(10)), (7, .number(20)), (8, .number(20))])
        // The official runtime applies the last value; no stronger forked
        // duplicate-key validation is claimed.
        #expect(try reader.read(duplicateProperty.data).artboards[0].width == 20)

        var ordinary = Fixture()
        ordinary.artboard("Panel", width: 10, height: 20)
        // Two identical property keys (9999) in the header ToC.
        var duplicateHeader = Data([82, 73, 86, 69, 7, 4, 0, 0x8f, 0x4e, 0x8f, 0x4e, 0, 5, 0, 0, 0])
        duplicateHeader.append(ordinary.data.dropFirst(8))
        #expect(try reader.read(duplicateHeader).artboards[0].width == 10)

        var wrongMajor = ordinary.data
        wrongMajor[4] = 6
        #expect(throws: RiveMetadataError.self) { try reader.read(wrongMajor) }
        var invalidName = Fixture()
        invalidName.object(1, [(4, .bytes([0xff])), (7, .number(10)), (8, .number(20))])
        #expect(throws: RiveMetadataError.self) { try reader.read(invalidName.data) }
    }

    @Test func configurationWarnsOnUnknownKeysByDefault() throws {
        let json = #"{"zUnexpected":{"ignored":true},"aliases":{"panel":"welcome"},"includeMetadata":false,"aUnexpected":null}"#
        let configuration = try JSONDecoder().decode(RiveCatalogConfiguration.self, from: Data(json.utf8))
        #expect(configuration.aliases == ["panel": "welcome"])
        #expect(!configuration.configurationWarningsAsErrors)
        #expect(configuration.configurationWarnings == [
            #"Unknown catalog configuration keys: "aUnexpected", "includeMetadata", "zUnexpected""#
        ])
    }

    @Test func configurationWarningsCanBePromotedToErrors() throws {
        let decoder = JSONDecoder()
        let permissive = try decoder.decode(RiveCatalogConfiguration.self,
            from: Data(#"{"unexpected":false,"configurationWarningsAsErrors":false}"#.utf8))
        #expect(!permissive.configurationWarningsAsErrors)
        #expect(permissive.configurationWarnings == [#"Unknown catalog configuration keys: "unexpected""#])
        for json in [
            #"{"configurationWarningsAsErrors":true,"unexpected":true}"#,
            #"{"unexpected":true,"configurationWarningsAsErrors":true}"#,
            #"{"configurationWarningsAsErrors":true,"includeMetadata":false}"#,
        ] {
            #expect(throws: RiveMetadataError.self) {
                try decoder.decode(RiveCatalogConfiguration.self, from: Data(json.utf8))
            }
        }
    }

    @Test func configurationRejectsInvalidJSONAndKnownTypes() throws {
        let decoder = JSONDecoder()
        for json in [
            "{", "[]", "null", "true",
            #"{"aliases":null}"#,
            #"{"aliases":[]}"#,
            #"{"aliases":{"panel":1}}"#,
            #"{"configurationWarningsAsErrors":null}"#,
            #"{"configurationWarningsAsErrors":"true"}"#,
            #"{"configurationWarningsAsErrors":1}"#,
            #"{"configurationWarningsAsErrors":false,"aliases":null,"unexpected":true}"#,
            #"{"configurationWarningsAsErrors":true,"aliases":[],"unexpected":true}"#,
        ] {
            #expect(throws: DecodingError.self) {
                try decoder.decode(RiveCatalogConfiguration.self, from: Data(json.utf8))
            }
        }
    }

    @Test func configurationAllowsAliasesOnlyOrEmptyJSON() throws {
        let decoder = JSONDecoder()
        try expectEmptyConfiguration(decoder)
        try expectAliasesOnlyConfiguration(decoder)
        try expectStrictConfigurationRoundTrip(decoder)
    }

    private func expectEmptyConfiguration(_ decoder: JSONDecoder) throws {
        let empty = try decoder.decode(RiveCatalogConfiguration.self, from: Data("{}".utf8))
        let expected = RiveCatalogConfiguration()
        #expect(empty == expected)
        #expect(empty.configurationWarnings.isEmpty)
    }

    private func expectAliasesOnlyConfiguration(_ decoder: JSONDecoder) throws {
        let aliases = try decoder.decode(RiveCatalogConfiguration.self, from: Data(#"{"aliases":{"panel":"welcome"}}"#.utf8))
        let expected = RiveCatalogConfiguration(aliases: ["panel": "welcome"])
        #expect(aliases == expected)
    }

    private func expectStrictConfigurationRoundTrip(_ decoder: JSONDecoder) throws {
        let strict = try decoder.decode(RiveCatalogConfiguration.self,
            from: Data(#"{"configurationWarningsAsErrors":true,"aliases":{"panel":"welcome"}}"#.utf8))
        let expected = RiveCatalogConfiguration(aliases: ["panel": "welcome"], configurationWarningsAsErrors: true)
        #expect(strict == expected)
        #expect(strict.configurationWarnings.isEmpty)
        let encoded = try JSONEncoder().encode(strict)
        let decoded = try decoder.decode(RiveCatalogConfiguration.self, from: encoded)
        #expect(decoded == strict)
    }

    @Test func metadataIsAlwaysIncludedWithOrWithoutConfiguration() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var fixture = Fixture()
        fixture.object(435, [(557, .text("Controls"))])
        fixture.object(431, [(557, .text("level"))])
        fixture.object(1, [(4, .text("Panel")), (7, .number(10)), (8, .number(20)), (583, .int(0))])
        fixture.timeline("Open", fps: 24, frames: 48, loop: 1)
        fixture.machine("Main")
        let files = try ["opening_panel.riv", "welcome-panel.riv"].map { name in
            let url = directory.appendingPathComponent(name); try fixture.data.write(to: url); return url
        }
        let builder = try RiveCatalogBuilder()
        let decoder = JSONDecoder()
        let defaults = try builder.build(files: files)
        expectDefaultMetadata(defaults[0].metadata)

        let custom = try decoder.decode(RiveCatalogConfiguration.self,
            from: Data(#"{"aliases":{"opening_panel":"welcomePanel"}}"#.utf8))
        let full = try builder.build(files: files, configuration: custom)
        expectCustomMetadata(full)
        try expectConfigurationAndCatalogJSON(custom, defaults: defaults)
        #expect(full.map(\.metadata) == defaults.map(\.metadata))
        let aliasOnly = try builder.build(files: files, configuration: .init(aliases: ["opening_panel": "customPanel"]))
        #expect(aliasOnly[0].identifier == "customPanel")
        #expect(aliasOnly.map(\.metadata) == defaults.map(\.metadata))
    }

    private func expectDefaultMetadata(_ metadata: RiveFileMetadata) {
        #expect(metadata.artboards[0].name == "Panel")
        #expect(metadata.artboards[0].width == 10)
        expectValues(metadata.artboards[0].stateMachines, \.name, equalTo: ["Main"])
        #expect(metadata.artboards[0].timelines.first?.duration == 2)
        #expect(metadata.artboards[0].viewModelIndex == 0)
        #expect(metadata.viewModels[0].properties[0].type == "ViewModelPropertyNumber")
    }

    private func expectCustomMetadata(_ full: [RiveCatalogEntry]) {
        #expect(full[0].identifier == "welcomePanel")
        #expect(full[1].identifier == "welcomePanel_2")
        #expect(full[0].metadata.artboards[0].timelines.first?.duration == 2)
        #expect(full[0].metadata.artboards[0].viewModelIndex == 0)
        #expect(full[0].metadata.viewModels[0].properties[0].type == "ViewModelPropertyNumber")
    }

    private func expectConfigurationAndCatalogJSON(
        _ custom: RiveCatalogConfiguration,
        defaults: [RiveCatalogEntry]
    ) throws {
        let defaultsJSON = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(defaults)) as? [[String: Any]])
        let json = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(custom)) as? [String: Any])
        #expect(json["aliases"] as? [String: String] == ["opening_panel": "welcomePanel"])

        #expect(Set(json.keys) == ["aliases", "configurationWarningsAsErrors"])
        #expect(json["configurationWarningsAsErrors"] as? Bool == false)
        #expect(Set(defaultsJSON[0].keys) == ["resource", "identifier", "metadata"])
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
        let identifiers: Set<String> = Set(catalog.map(\.identifier))
        #expect(identifiers.count == names.count)
        expectGeneratedIdentifiers(catalog)
        expectInvalidResourceConfigurations(builder, files: files)
    }

    private func expectGeneratedIdentifiers(_ catalog: [RiveCatalogEntry]) {
        let expected: [(resource: String, identifier: String)] = [
            ("2 hello", "asset2Hello"),
            ("all-cases", "allCasesAsset"),
            ("metadata", "metadataAsset"),
            ("size", "sizeAsset"),
            ("raw-value", "rawValueAsset"),
        ]
        for pair in expected {
            #expect(catalog.contains { $0.resource == pair.resource && $0.identifier == pair.identifier },
                    "Missing generated identifier \(pair.identifier) for resource \(pair.resource)")
        }
        #expect(catalog.contains { $0.resource == "雪" })
    }

    private func expectInvalidResourceConfigurations(
        _ builder: RiveCatalogBuilder,
        files: [URL]
    ) {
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
