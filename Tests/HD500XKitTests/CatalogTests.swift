import Foundation
import Testing
@testable import HD500XKit

@Suite("Model catalog")
struct CatalogTests {
    @Test func fxCategoryComesFromTheModelType() {
        #expect(FXCategory(modelType: 0x0205_000D) == .distortion)
        #expect(FXCategory(modelType: 0x0204_001C) == .reverb)
        #expect(FXCategory(modelType: 0x0202_0020) == .delay)
        #expect(FXCategory(modelType: 0x0007_0005) == nil)      // an amp
        #expect(FXCategory(modelType: 0x020B_0001) == nil)      // no such category
    }

    @Test func ampKnobsWithoutTheEditor() {
        let catalog = ModelCatalog.builtIn
        // Slot 03 is DRIVE: the pedal's amp knobs, left to right, set slots 03 00 01 02 04 05.
        #expect(catalog.parameterName(0x3F10_0003, model: 0x0007_0005) == "DRIVE")
        #expect(catalog.parameterName(0x3F10_0000, model: 0x0007_0005) == "BASS")
        #expect(catalog.parameterName(0x3F10_0005, model: 0x0007_0005) == "CH VOL")
        #expect(catalog.parameterName(0x3F10_000B, model: 0x0007_0005) == "MASTER")
        #expect(catalog.parameterName(0x3F10_0007, model: 0x0007_0079) == "CONTOUR")  // bass amp
        #expect(catalog.parameterName(0x3F10_0001, model: 0x0205_000D) == nil)        // FX need the editor
        #expect(catalog.name(ofModel: 0x0107_FFFF) == "No Cab")
        #expect(catalog.name(ofModel: 0x0205_000D) == nil)
    }

    @Test func replaysRipRelativeStores() {
        // Code at 0x1000: three stores into a 16-byte table at 0x2000, with junk around them.
        let code: [UInt8] = [0x55, 0x48, 0x89, 0xE5]                                   // push rbp; mov rbp, rsp
            + [0xC7, 0x05] + le32(0x2000 - (0x1004 + 10)) + le32(0x0205_000D)          // dword at +0
            + [0xC6, 0x05] + le32(0x2004 - (0x100E + 7)) + [0x05]                       // byte at +4
            + [0x48, 0xC7, 0x05] + le32(0x2008 - (0x1015 + 11)) + le32(0xFFFF_FFFF)     // qword -1 at +8
            + [0xC7, 0x05] + le32(0x3000 - (0x1020 + 10)) + le32(0x1234_5678)          // outside: ignored
        let image = LineSixEditorReader.replayStores(code: code, codeAddress: 0x1000, target: 0x2000..<0x2010)
        #expect(image.u32LE(at: 0) == 0x0205_000D)
        #expect(image[4] == 5)
        #expect(image.u64LE(at: 8) == UInt64.max)
    }

    @Test func parsesLineSixStringTables() throws {
        let xml = """
        \u{FEFF}<?xml version="1.0" encoding="utf-8"?>
        <L6StringBox Name="x">
          <L6StringGroup ID="MDLS">
            <L6StringEntry ID="TBDR" eng="Test Drive"/>
            <L6StringEntry ID="RDHN" eng="Fizz &amp; Pop"/>
          </L6StringGroup>
          <L6StringGroup ID="PRMS"><L6StringEntry ID="DRIV" eng="DRIVE"/></L6StringGroup>
        </L6StringBox>
        """
        let groups = try LangFile.parse(Data(xml.utf8))
        #expect(groups["MDLS"]?["TBDR"] == "Test Drive")
        #expect(groups["MDLS"]?["RDHN"] == "Fizz & Pop")
        #expect(groups["PRMS"]?["DRIV"] == "DRIVE")
        #expect(LineSixEditorReader.codeValue("TBDR") == 0x5442_4452)
        #expect(LineSixEditorReader.codeString(0x5442_4452) == "TBDR")
    }

    @Test func readsThePictureIndex() throws {
        // Two pictures in a 200-byte file; one entry points past the end and is dropped.
        func be32(_ v: UInt32) -> [UInt8] { [UInt8(v >> 24), UInt8(v >> 16 & 0xFF), UInt8(v >> 8 & 0xFF), UInt8(v & 0xFF)] }
        let index = [0, 1, 0x01, 0x0C] + be32(16) + be32(40) + be32(1) + be32(1)
            + [0, 1, 0x00, 0xE9] + be32(56) + be32(60) + be32(2) + be32(1)
            + [0, 1, 0x00, 0x05] + be32(190) + be32(50) + be32(1) + be32(1)
        let entries = try LineSixPictures.parseIndex(index, count: 3, fileSize: 200)
        #expect(entries.count == 2)
        #expect(entries[0x010C] == LineSixPictures.Entry(offset: 16, size: 40, frames: 1))
        #expect(entries[0x00E9]?.frames == 2)
        #expect(LineSixEditorReader.pictureID(0x0001_00D8) == 0x00D8)
        #expect(LineSixEditorReader.pictureID(0x7FFF_FFFF) == nil)
        #expect(ModelCatalog.builtIn.pictureData(ofModel: 0x0205_000D) == nil)
    }

    static let editor = URL(fileURLWithPath: "/Applications/Line6/POD HD500X Edit.app")

    /// Facts checked against Line 6's editor and the pedal. Runs only where POD HD500X Edit is installed.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: editor.path)))
    func readsNamesFromTheInstalledEditor() throws {
        let catalog = try LineSixEditorReader.read(app: Self.editor)
        #expect(catalog.namedModelCount > 200)
        for model: UInt32 in [0x0205_000D, 0x0007_0005, 0x0107_0003] {   // a distortion, an amp, a cab
            #expect(catalog.name(ofModel: model)?.isEmpty == false)
        }
        #expect(catalog.parameters(ofModel: 0x0205_000D).map(\.name) == ["DRIVE", "BASS", "MID", "TREBLE", "OUTPUT"])
        #expect(catalog.parameters(ofModel: 0x0204_001C).map(\.id) == [0x3F10_0001, 0x3F10_0002, 0x3F10_0003, 0x3F10_0005])
        // Secondary settings come after the main knobs.
        #expect(catalog.parameters(ofModel: 0x020C_000A).map(\.name) == ["LO GAIN", "HI GAIN", "GAIN", "LO FREQ", "HI FREQ"])
        #expect(catalog.parameterName(0x3F00_1801, model: 0x0209_0003) == "KEY")         // harmonizer
        // Amp knob labels follow the model, and preamp-only models have no power-amp knobs.
        #expect(catalog.parameterName(0x3F10_0001, model: 0x0007_0081) == "CUT")         // A30 Fawn Nrm
        #expect(catalog.parameters(ofModel: 0x0007_0082).count == 6)                       // A30 Fawn Nrm Pre
    }

    /// Every amp, cab and FX model has a drawing in the editor's picture bundle.
    @Test(.enabled(if: FileManager.default.fileExists(atPath: editor.path)))
    func readsPicturesFromTheInstalledEditor() throws {
        let catalog = try LineSixEditorReader.read(app: Self.editor)
        let models = catalog.modelTypes.filter { [0x0007, 0x0107].contains($0 >> 16) || $0 >> 24 == 0x02 }
        let missing = models.filter { catalog.modelPictures[$0] == nil }
        #expect(missing.isEmpty, "no picture for \(missing.map { String($0, radix: 16) })")
        for type: UInt32 in [0x0007_0005, 0x0107_0003, 0x0205_000E, 0x0204_001C] {
            let png = try #require(catalog.pictureData(ofModel: type))
            #expect(png.starts(with: [0x89, 0x50, 0x4E, 0x47]))
            #expect(png.count > 1000)
        }
        #expect(catalog.pictureData(ofModel: 0x0107_FFFF) == nil)                          // No Cab
    }
}

private func le32(_ v: Int) -> [UInt8] {
    let u = UInt32(truncatingIfNeeded: v)
    return [UInt8(u & 0xFF), UInt8(u >> 8 & 0xFF), UInt8(u >> 16 & 0xFF), UInt8(u >> 24)]
}
