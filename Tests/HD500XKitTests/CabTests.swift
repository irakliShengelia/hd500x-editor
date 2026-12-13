import Foundation
import Testing
@testable import HD500XKit

@Suite("Cab settings")
struct CabTests {
    func msg(_ hex: String) -> Message {
        try! Message(bytes: hex.split(separator: " ").map { UInt8($0, radix: 16)! })
    }

    @Test func settingsLiveWherePODHD500XEditKeepsThem() {
        var b = BodyBuilder()
        b.block(.cabA, model: 0x0107_0003, lane: 7)
        b.block(.cabB, model: 0x0107_0005, lane: 8)
        b.bytes[0xFF8] = 3                                               // MIC A
        b.bytes.setU32LE(Float(0.1).bitPattern, at: 0xD4C)               // E.R. A
        b.bytes.setU32LE(Float(0.4).bitPattern, at: 0xD54)               // E.R. B
        let cabB = PresetBody.offset(of: .cabB)
        b.bytes.setU32LE(Float(0.75).bitPattern, at: cabB + 16 + 3 * 20 + 4)   // DECAY B: record 3's value
        let body = b.body
        #expect(body.cabSetting(.mic, .cabA) == 3)
        #expect(body.cabSetting(.earlyReflections, .cabA) == 0.1)
        #expect(body.cabSetting(.earlyReflections, .cabB) == 0.4)
        #expect(body.cabSetting(.decay, .cabB) == 0.75)
        #expect(body.cabSetting(.mic, .ampA) == nil)
        #expect(body.cabSettings(.cabA).map(\.setting) == CabSetting.allCases)
        // The cab's records carry no parameter ids, so they stay out of the parameter list.
        #expect(body.blocks.first { $0.slot == .cabB }!.parameters.isEmpty)
    }

    @Test func editsChangeOnlyTheirBytes() {
        var b = BodyBuilder()
        b.block(.cabA, model: 0x0107_0003, lane: 7)
        let original = b.body
        var body = original
        for (setting, value) in [(CabSetting.mic, Float(6)), (.lowCut, 0.25), (.thump, 0.8)] {
            let set = body.setCabSetting(setting, .cabA, value: value)
            #expect(set && body.cabSetting(setting, .cabA) == value)
        }
        let notACab = body.setCabSetting(.lowCut, .fx(1), value: 0.5)
        #expect(!notACab)
        body.setCabSetting(.mic, .cabB, value: 12)                         // clamped to the 8 mics
        #expect(body.cabSetting(.mic, .cabB) == 7)
        let changed = Set(zip(original.bytes, body.bytes).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset))
        let cabA = PresetBody.offset(of: .cabA)
        #expect(changed.isSubset(of: [0xFF8, 0xFF9] + Array(cabA + 20..<cabA + 24) + Array(cabA + 60..<cabA + 64)))
        #expect(!body.hasSameSettings(as: original))
    }

    @Test func settingNumbersAlternateAAndB() {
        #expect(CabSetting.mic.settingID(.cabA) == 0x34 && CabSetting.mic.settingID(.cabB) == 0x35)
        #expect(CabSetting.earlyReflections.settingID(.cabB) == 0x33)
        #expect(CabSetting.lowCut.settingID(.cabA) == 0x57 && CabSetting.decay.settingID(.cabB) == 0x5E)
        #expect(CabSetting.mic.settingID(.ampA) == nil)
        #expect(CabSetting.from(settingID: 0x5A)! == (.resLevel, .cabB))
        #expect(CabSetting.from(settingID: 0x26) == nil)                 // not a cab setting
    }

    /// Pushes captured from an HD500X after a cab change, mirrored into the edit buffer.
    @Test func pushedSettingsAreMirrored() {
        var b = BodyBuilder()
        b.block(.cabA, model: 0x0107_0003, lane: 7)
        var body = b.body
        let resA = PODEvent(msg("05 00 0A 08 00 40 00 16 00 00 00 00 01 00 00 00 59 00 00 00 00 00 00 3F"))
        let micA = PODEvent(msg("05 00 0A 08 00 40 00 16 00 00 00 00 00 00 00 00 34 00 00 00 03 00 00 00"))
        let erB = PODEvent(msg("05 00 0A 08 00 40 00 16 00 00 00 00 01 00 00 00 33 00 00 00 CD CC CC 3E"))
        let other = PODEvent(msg("05 00 0A 08 00 40 00 16 00 00 00 00 00 00 00 00 26 00 00 00 01 00 00 00"))
        let updates = [resA, micA, erB, other].map { body.apply($0) }
        #expect(updates == [.applied, .applied, .applied, .needsReload])
        #expect(body.cabSetting(.resLevel, .cabA) == 0.5)
        #expect(body.cabSetting(.mic, .cabA) == 3)
        #expect(body.cabSetting(.earlyReflections, .cabB) == 0.4)
    }

    /// The bytes POD HD500X Edit's `SetSysParam` sends: the same layout the pedal pushes.
    @Test func writesMatchLineSixsLayout() {
        let lowCut = Message.request(.presetSetting, [0, 1, CabSetting.lowCut.settingID(.cabA)!, Float(0.25).bitPattern])
        #expect(lowCut.hex == "05 00 0A 40 01 08 00 16 00 00 00 00 01 00 00 00 57 00 00 00 00 00 80 3E")
        let mic = Message.request(.presetSetting, [0, 0, CabSetting.mic.settingID(.cabB)!, 4])
        #expect(mic.hex == "05 00 0A 40 01 08 00 16 00 00 00 00 00 00 00 00 35 00 00 00 04 00 00 00")
    }

    static let editor = URL(fileURLWithPath: "/Applications/Line6/POD HD500X Edit.app")

    @Test(.enabled(if: FileManager.default.fileExists(atPath: editor.path)))
    func readsMicsFromTheInstalledEditor() throws {
        let catalog = try LineSixEditorReader.read(app: Self.editor)
        let mics = (0..<CabSetting.micCount).map { catalog.micName($0) }
        #expect(mics.allSatisfy { !$0.isEmpty && !$0.hasPrefix("Mic ") })   // the editor's names, not ours
        #expect(Set(mics).count == CabSetting.micCount)
        for mic in 0..<CabSetting.micCount {
            #expect(catalog.micPictureData(mic)?.starts(with: [0x89, 0x50, 0x4E, 0x47]) == true)
        }
        #expect(catalog.name(of: .lowCut) == "LOW CUT")
        #expect(catalog.name(of: .earlyReflections) == "E.R.")
        #expect(ModelCatalog.builtIn.micName(2) == "Mic 3")
    }
}
