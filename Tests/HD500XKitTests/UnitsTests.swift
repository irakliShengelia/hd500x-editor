import Foundation
import Testing
@testable import HD500XAgent
@testable import HD500XKit

/// Invented model names and words: tests don't use Line 6's.
private let delay: UInt32 = 0x0202_0001
private let stereoDelay: UInt32 = 0x0202_0002
private let unitsCatalog = ModelCatalog(
    source: .builtIn,
    modelNames: [delay: "Test Delay", stereoDelay: "Test Stereo Delay"],
    fxParameters: [
        delay: [ParameterInfo(id: 0x3F10_0000, name: "TIME", format: 16),
                ParameterInfo(id: 0x3F10_0001, name: "MIX", format: 1),
                ParameterInfo(id: 0x3F20_0000, name: "TEMPO SYNC", format: 4, isMain: false),
                ParameterInfo(id: 0x3F10_0002, name: "SHAPE", format: 20, isMain: false)],
        stereoDelay: [ParameterInfo(id: 0x3F10_0000, name: "L TIME", format: 16),
                      ParameterInfo(id: 0x3F10_0002, name: "R TIME", format: 16),
                      ParameterInfo(id: 0x3F20_0000, name: "SYNC LEFT", format: 4, isMain: false),
                      ParameterInfo(id: 0x3F20_0030, name: "SYNC RIGHT", format: 4, isMain: false)],
    ],
    ampKnobLabels: [:], preampOnly: [],
    menuWords: ["SINE": "Wave A", "SQRE": "Wave B", "OFF_": "No", "ON__": "Yes"]
)

private func knob(_ value: Float, id: UInt32 = 0x3F10_0000) -> Parameter {
    Parameter(id: id, rawValue: value.bitPattern, heel: 0, toe: 0, controller: 0)
}

@Suite("Real units")
struct UnitsTests {
    @Test func knobsReadInTheirUnits() {
        let time = Units.knob(type: 16)
        #expect(time.text(0) == "20 ms")
        #expect(time.text(1) == "2000 ms")
        #expect(time.text(0.5) == "1010 ms")
        #expect(time.followsTempo)
        #expect(Units.knob(type: 5).text(0.25) == "-6.0 dB")
        #expect(Units.knob(type: 5).text(0.5) == "0.0 dB")
        #expect(Units.knob(type: 9).text(0.5) == "-40 dB")
        #expect(Units.knob(type: 13).text(0) == "0.1 Hz")
        #expect(Units.knob(type: 27).text(1) == "20.0 kHz")
        #expect(Units.knob(type: 26).text(0) == "20 Hz")
        #expect(Units.knob(type: 20).text(0.75) == "+12.0 semitones")
        #expect(Units.knob(type: 22).text(0.5) == "Center")
        #expect(Units.knob(type: 22).text(0.3) == "40% L")
        #expect(Units.knob(type: 22).text(1) == "100% R")
        #expect(Units.knob(type: 1) == .percent)
        #expect(Units.knob(type: 99) == .percent)
        #expect(CabSetting.lowCut.scale.text(1) == "500 Hz")
        #expect(CabSetting.thump.scale == .percent)
    }

    @Test func readingsTurnBackIntoKnobPositions() throws {
        let time = Units.knob(type: 16)
        #expect(time.parse("350 ms") == 350)
        #expect(time.parse("0.35 s") == 350)
        #expect(time.parse("350") == 350)
        #expect(abs(time.value(forDisplay: 350) - Float(330.0 / 1980)) < 1e-6)
        #expect(time.value(forDisplay: 5000) == 1)
        #expect(Units.knob(type: 5).parse("-3 dB") == -3)
        #expect(Units.knob(type: 27).parse("12.5 kHz") == 12.5)
        #expect(Units.knob(type: 27).parse("12000") == 12)
        #expect(Units.knob(type: 27).parse("12000 Hz") == 12)
        #expect(Units.knob(type: 11).parse("1.2 kHz") == 1200)
        #expect(Units.knob(type: 22).parse("40% L") == -40)
        #expect(Units.knob(type: 22).parse("R 25") == 25)
        #expect(Units.knob(type: 22).parse("center") == 0)
        #expect(Units.knob(type: 20).parse("-7 st") == -7)
        #expect(time.parse("loud") == nil)
    }

    @Test func menusHaveTheirChoicesAtEvenSteps() throws {
        let onOff = try #require(Units.choiceList(type: 15, words: ["OFF_": "No", "ON__": "Yes"]))
        #expect(onOff.choices.map(\.label) == ["No", "Yes"])
        #expect(onOff.choices.map(\.value) == [0, 1])
        let freqs = try #require(Units.choiceList(type: 29, words: [:]))
        #expect(freqs.choices.count == 8)
        #expect(freqs.choices[1].value == 0.125)
        #expect(freqs.choices[7].value == 0.875)
        let steps = try #require(Units.choiceList(type: 23, words: [:]))
        #expect(steps.choices.count == 19)
        #expect(steps.choices.first?.label == "MUTE")   // a word without the editor's strings
        #expect(steps.choices[16].label == "16")
        #expect(steps.choices.last?.value == 1)
        let phase = try #require(Units.choiceList(type: 28, words: [:]))
        #expect(phase.choices.map(\.value) == [0, 1])
        #expect(phase.label(of: knob(0.9)) == "180°")
        #expect(Units.choiceList(type: 99, words: [:]) == nil)
    }

    @Test func smartHarmonyKeyScaleAndShift() throws {
        let shift = try #require(Units.choiceList(type: 3, words: [:]))
        #expect(shift.isInteger)
        #expect(shift.choices.count == 17)
        #expect(shift.choices.map(\.label).prefix(3) == ["-9th", "-8th", "-7th"])
        #expect(shift.choices[8].label == "None")
        #expect(shift.choices[9...11].map(\.label) == ["2nd", "3rd", "4th"])
        let minusTwo = Parameter(id: 0x3F00_1802, rawValue: UInt32(bitPattern: -2), heel: 0, toe: 0, controller: 0)
        #expect(shift.label(of: minusTwo) == "-3rd")
        let key = try #require(Units.choiceList(type: 1, words: [:]))
        #expect(key.choices[4].label == "C#")
        #expect(key.choices[4].value == 4)
    }

    @Test func tempoSyncNotes() {
        #expect(Units.syncNote(0) == nil)
        #expect(Units.syncNote(2) == "Whole")
        #expect(Units.syncNote(7) == "1/4")
        #expect(Units.syncNote(9) == "Dotted 1/8")
        #expect(Units.syncNote(20) == "1/64 triplet")
        #expect(Units.syncNote(1) == "1/4")
        #expect(Units.syncNote(30) == "1/4")
    }

    @Test func theCatalogKnowsEachParametersUnits() throws {
        #expect(unitsCatalog.display(of: 0x3F10_0000, model: delay)?.scale?.unit == .milliseconds)
        #expect(unitsCatalog.display(of: 0x3F10_0001, model: delay) == .knob(.percent))
        #expect(unitsCatalog.display(of: 0x3F10_0002, model: delay)?.choiceList?.choices.map(\.label) == ["Wave A", "Wave B"])
        #expect(unitsCatalog.display(of: 0x3F10_0003, model: 0x0007_0001) == .knob(.percent))   // amps
        #expect(unitsCatalog.display(of: 0x3F00_1801, model: 0x0209_0003) == nil)               // KEY without the editor
        #expect(unitsCatalog.valueText(of: knob(0.5), model: delay) == "1010 ms")
        #expect(unitsCatalog.valueText(of: knob(1, id: 0x3F10_0002), model: delay) == "Wave B")
    }

    @Test func syncedKnobsShowTheirNote() throws {
        var b = BodyBuilder()
        b.block(.fx(1), model: delay, lane: 3, params: [(0x3F10_0000, 0.3), (0x3F10_0001, 0.5)])
        b.block(.fx(2), model: stereoDelay, lane: 3, params: [(0x3F10_0000, 0.3), (0x3F10_0002, 0.3)])
        b.bytes[PresetBody.offset(of: .fx(1)) + 9] = 9
        b.bytes[PresetBody.offset(of: .fx(2)) + 9] = 7
        b.bytes[PresetBody.offset(of: .fx(2)) + 10] = 10
        let blocks = b.body.blocks
        let fx1 = try #require(blocks.first { $0.slot == .fx(1) })
        let fx2 = try #require(blocks.first { $0.slot == .fx(2) })
        #expect(unitsCatalog.syncedNote(of: 0x3F10_0000, in: fx1) == "Dotted 1/8")
        #expect(unitsCatalog.syncedNote(of: 0x3F10_0001, in: fx1) == nil)   // MIX doesn't follow tempo
        #expect(unitsCatalog.syncedNote(of: 0x3F10_0000, in: fx2) == "1/4")
        #expect(unitsCatalog.syncedNote(of: 0x3F10_0002, in: fx2) == "1/8")
        b.bytes[PresetBody.offset(of: .fx(1)) + 9] = 0
        let unsynced = try #require(b.body.blocks.first { $0.slot == .fx(1) })
        #expect(unitsCatalog.syncedNote(of: 0x3F10_0000, in: unsynced) == nil)
    }

    @Test func tempoSyncIsANoteMenu() throws {
        var b = BodyBuilder()
        b.block(.fx(1), model: delay, lane: 3, params: [(0x3F10_0000, 0.3)])
        b.block(.fx(2), model: stereoDelay, lane: 3, params: [(0x3F10_0000, 0.3), (0x3F10_0002, 0.3)])
        b.bytes[PresetBody.offset(of: .fx(1)) + 9] = 1          // read as a quarter note
        b.bytes[PresetBody.offset(of: .fx(2)) + 10] = 12
        var body = b.body
        let fx1 = try #require(body.blocks.first { $0.slot == .fx(1) })
        let sync = try #require(unitsCatalog.syncParameters(of: fx1).first)
        #expect(sync.id == ParameterID.tempoSync && sync.isInteger && sync.intValue == 7)
        #expect(unitsCatalog.allParameters(of: fx1).map(\.id) == [0x3F10_0000, ParameterID.tempoSync])
        #expect(unitsCatalog.valueText(of: sync, model: delay) == "1/4")
        let notes = try #require(unitsCatalog.display(of: ParameterID.tempoSync, model: delay)?.choiceList)
        #expect(notes.isInteger && notes.choices.count == 20)
        #expect(notes.choices.first?.label == "No")             // the editor's word for off
        #expect(notes.choices.last.map { ($0.label, $0.value) } ?? ("", 0) == ("1/64 triplet", 20))
        let fx2 = try #require(body.blocks.first { $0.slot == .fx(2) })
        #expect(unitsCatalog.syncParameters(of: fx2).map(\.intValue) == [0, 12])

        // The pedal reports a change as 0x14 (SYNC RIGHT as 0x31); both land in the block header.
        let left = PODEvent(Message.request(.tempoSync, [0, 4, 9]))
        guard case let .parameterChanged(.value, slot?, _, id, _) = left else { Issue.record("\(left)"); return }
        #expect(slot == .fx(1) && id == ParameterID.tempoSync)
        let appliedLeft = body.apply(left)
        let appliedRight = body.apply(PODEvent(Message.request(.syncRight, [0, 5, 3])))
        #expect(appliedLeft == .applied && appliedRight == .applied)
        #expect(body.bytes[PresetBody.offset(of: .fx(1)) + 9] == 9)
        #expect(body.bytes[PresetBody.offset(of: .fx(2)) + 10] == 3)
        let setOff = body.setParameter(.fx(1), id: ParameterID.tempoSync, rawValue: 0)
        #expect(setOff)
        #expect(body.blocks.first { $0.slot == .fx(1) }?.syncNote == 0)

        // Footswitch assignments arrive as 0x32.
        let appliedSwitch = body.apply(PODEvent(Message.request(.footswitchAssign, [0, 4, 3])))
        #expect(appliedSwitch == .applied)
        #expect(body.blocks.first { $0.slot == .fx(1) }?.footswitch == 3)
    }

    @Test func agentsGiveReadingsOrChoices() throws {
        let display = unitsCatalog.display(of: 0x3F10_0000, model: delay)
        let time = knob(0.3)
        guard case .float(let v) = try ParameterValue.parse("350 ms", for: time, name: "TIME", display: display) else {
            Issue.record("not a float"); return
        }
        #expect(abs(v - Float(330.0 / 1980)) < 1e-6)
        #expect(try ParameterValue.parse(0.25, for: time, name: "TIME", display: display) == .float(0.25))
        #expect(throws: ToolFailure.self) { try ParameterValue.parse("3000 ms", for: time, name: "TIME", display: display) }
        #expect(throws: ToolFailure.self) { try ParameterValue.parse(350, for: time, name: "TIME", display: display) }
        #expect(throws: ToolFailure.self) { try ParameterValue.parse("loud", for: time, name: "TIME", display: display) }

        let shape = unitsCatalog.display(of: 0x3F10_0002, model: delay)
        #expect(try ParameterValue.parse("wave b", for: knob(0, id: 0x3F10_0002), name: "SHAPE", display: shape) == .float(1))
        #expect(try ParameterValue.parse(true, for: knob(0, id: 0x3F10_0002), name: "SHAPE", display: shape) == .float(1))
        #expect(try ParameterValue.parse(0.2, for: knob(0, id: 0x3F10_0002), name: "SHAPE", display: shape) == .float(0))
        #expect(throws: ToolFailure.self) { try ParameterValue.parse("Triangle", for: knob(0, id: 0x3F10_0002), name: "SHAPE", display: shape) }

        let shift = ParameterDisplay.choices(Units.choiceList(type: 3, words: [:])!)
        let shiftParameter = Parameter(id: 0x3F00_1802, rawValue: 0, heel: 0, toe: 0, controller: 0)
        #expect(try ParameterValue.parse("-3rd", for: shiftParameter, name: "SHIFT", display: shift) == .int(-2))
        #expect(try ParameterValue.parse(5, for: shiftParameter, name: "SHIFT", display: shift) == .int(5))
        #expect(throws: ToolFailure.self) { try ParameterValue.parse(9, for: shiftParameter, name: "SHIFT", display: shift) }

        let heelToe = try PedalSetting.parse(pedal: "EXP 1", heel: "100 ms", toe: 1, for: time, name: "TIME",
                                             scale: Units.knob(type: 16))
        #expect(abs((heelToe.heel ?? 0) - Float(80.0 / 1980)) < 1e-6)
        #expect(heelToe.toe == 1)
    }

    @Test func tonesDescribeUnitsChoicesAndSync() throws {
        var b = BodyBuilder()
        b.block(.fx(1), model: delay, lane: 3, params: [(0x3F10_0000, 0.5), (0x3F10_0001, 0.5), (0x3F10_0002, 1)])
        b.bytes[PresetBody.offset(of: .fx(1)) + 9] = 10
        let fx1 = try #require(b.body.blocks.first { $0.slot == .fx(1) })
        let describer = ToneDescriber(catalog: unitsCatalog)
        let parameters = try #require(describer.describe(fx1)["parameters"]?.arrayValue)
        let time = try #require(parameters.first { $0["name"] == "TIME" })
        #expect(time["value"] == 0.5)
        #expect(time["display"] == "1010 ms")
        #expect(time["range"] == "20 to 2000 ms")
        #expect(time["syncedTo"] == "1/8")
        let mix = try #require(parameters.first { $0["name"] == "MIX" })
        #expect(mix["display"] == nil)
        let shape = try #require(parameters.first { $0["name"] == "SHAPE" })
        #expect(shape["value"] == "Wave B")
        #expect(shape["choices"]?.arrayValue?.count == 2)
    }

    static let editor = URL(fileURLWithPath: "/Applications/Line6/POD HD500X Edit.app")

    @Test(.enabled(if: FileManager.default.fileExists(atPath: editor.path)))
    func readsUnitsFromTheInstalledEditor() throws {
        let catalog = try LineSixEditorReader.read(app: Self.editor)
        func display(_ model: UInt32, _ id: UInt32) -> ParameterDisplay? { catalog.display(of: id, model: model) }
        #expect(display(0x0202_0013, 0x3F10_0000)?.scale?.rangeText == "20 to 2000 ms")       // Stereo Delay L TIME
        #expect(display(0x0200_0013, 0x3F10_0001)?.scale?.rangeText == "-96.0 to 0.0 dB")     // gate CLOSE
        #expect(display(0x020C_000E, 0x3F10_0005)?.scale?.unit == .kilohertz)                  // preamp EQ LPF
        #expect(display(0x0207_0005, 0x3F10_0001)?.scale?.unit == .pan)                        // Pan PAN
        #expect(display(0x0209_0002, 0x3F10_0001)?.scale?.unit == .semitones)                  // pitch shifter PITCH
        #expect(display(0x0203_0043, 0x3F10_0001)?.choiceList?.choices.count == 19)            // step tremolo STEP 1
        #expect(display(0x0203_002F, 0x3F10_0002)?.choiceList?.choices.map(\.label) == ["Triangle", "Sine", "Square"])
        #expect(display(0x020C_000E, 0x3F10_0001)?.choiceList?.choices.count == 2)             // preamp EQ PHASE
        #expect(display(0x0209_0003, 0x3F00_1803)?.choiceList?.choices.first?.label == "Major") // harmonizer SCALE
        #expect(display(0x0209_0003, 0x3F00_1802)?.choiceList?.isInteger == true)               // SHIFT
        // Every FX parameter the editor lists gets a knob or a menu it knows.
        for type in catalog.modelTypes where type >> 24 == 0x02 {
            for info in catalog.parameters(ofModel: type) where info.id != ParameterID.tempoSync && info.id != ParameterID.secondTempoSync {
                #expect(display(type, info.id) != nil, "\(catalog.name(ofModel: type) ?? "?") \(info.name)")
            }
        }
    }
}
