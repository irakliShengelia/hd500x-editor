import Foundation
import Testing
@testable import HD500XKit

@Suite("Writing")
struct WritingTests {
    @Test func editsChangeOnlyTheirBytes() {
        var b = BodyBuilder(name: "Heavy Chords")
        b.block(.fx(3), model: 0x0205_000D, lane: 0, on: false, params: [(0x3F10_0001, 0.25), (0x3F10_0002, 0.5)])
        let original = b.body
        var body = original

        let found = body.setParameter(.fx(3), id: 0x3F10_0002, rawValue: Float(0.75).bitPattern)
        let missing = body.setParameter(.fx(3), id: 0x3F10_0009, rawValue: 0)     // no such parameter
        #expect(found && !missing)
        body.setActive(.fx(3), true)
        let fx3 = body.blocks.first { $0.slot == .fx(3) }!
        #expect(fx3.isActive)
        #expect(fx3.parameters.map(\.value) == [0.25, 0.75])

        let changed = zip(original.bytes, body.bytes).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
        let base = PresetBody.offset(of: .fx(3))
        #expect(changed.allSatisfy { $0 == base + 8 || (base + 16 + 20 + 4..<base + 16 + 20 + 8).contains($0) })
    }

    @Test func switchStatesAndPedalPositionsAreNotEdits() {
        var b = BodyBuilder()
        b.block(.fx(1), model: 0x0200_0011, lane: 0, on: false, params: [(0x3F10_0000, 0.5)])
        let saved = b.body
        var playing = saved
        playing.setActive(.fx(1), true)
        playing.bytes[0xC32] = 0x7D            // expression pedal moved
        #expect(playing.hasSameSettings(as: saved))
        playing.setParameter(.fx(1), id: 0x3F10_0000, rawValue: Float(0.6).bitPattern)
        #expect(!playing.hasSameSettings(as: saved))
    }

    @Test func namesArePaddedWithSpaces() {
        var body = BodyBuilder(name: "Old name here!!").body
        body.setName("Kedlebi")
        #expect(Array(body.bytes[0..<16]) == Array("Kedlebi         ".utf8))
        #expect(body.name == "Kedlebi")
        body.setName("A name that is far too long")
        #expect(body.name == "A name that is f")
        #expect(PresetBody.storableName("Café ✓") == "Caf? ?")
    }

    @Test func pedalRangesAndAssignmentsChangeOnlyTheirBytes() {
        var b = BodyBuilder()
        b.block(.fx(2), model: 0x0206_0012, lane: 0, on: true, params: [(0x3F10_0001, 0.5), (0x3F10_0005, 1)])
        let original = b.body
        var body = original
        let heelSet = body.setParameter(.fx(2), id: 0x3F10_0001, field: .heel, value: 0.125)
        let toeSet = body.setParameter(.fx(2), id: 0x3F10_0001, field: .toe, value: 0.875)
        let assigned = body.setController(.fx(2), id: 0x3F10_0001, controller: 1)
        let missing = body.setController(.fx(2), id: 0x3F10_0009, controller: 1)     // no such parameter
        #expect(heelSet && toeSet && assigned && !missing)
        let p = body.blocks.first { $0.slot == .fx(2) }!.parameters[0]
        #expect(p.heel == 0.125 && p.toe == 0.875 && p.controller == 1 && p.value == 0.5)

        let record = PresetBody.offset(of: .fx(2)) + 16
        let changed = zip(original.bytes, body.bytes).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
        #expect(changed.allSatisfy { (record + 8..<record + 17).contains($0) })
    }

    /// A pedal assignment in the 0x30 layout Line 6's editor sends (not yet seen pushed by the pedal).
    @Test func pedalAssignmentsAreMirrored() throws {
        var b = BodyBuilder()
        b.block(.fx(2), model: 0x0206_0012, lane: 0, on: true, params: [(0x3F10_0001, 0.5)])
        var body = b.body
        let bytes = Message.request(.paramController, [0, BlockSlot.fx(2).wireItem, 0, 0x3F10_0001, 2]).bytes
        let event = PODEvent(try Message(bytes: bytes))
        #expect(event == .controllerChanged(slot: .fx(2), item: 5, parameterID: 0x3F10_0001, controller: 2))
        let applied = body.apply(event)
        #expect(applied == .applied)
        #expect(body.blocks.first { $0.slot == .fx(2) }!.parameters[0].controller == 2)
        let unknown = body.apply(.controllerChanged(slot: .fx(2), item: 5, parameterID: 0x3F10_0009, controller: 1))
        #expect(unknown == .needsReload)
    }

    /// The bytes Line 6's editor sends, as built by `Message.request`.
    @Test func writeMessagesMatchLineSixsLayout() {
        let knob = Message.request(.paramValue, [0, BlockSlot.ampA.wireItem, 1, 0x3F10_0003, Float(0.5).bitPattern])
        #expect(knob.hex == "06 00 0A 40 01 08 00 2D 00 00 00 00 00 00 00 00 01 00 00 00 03 00 10 3F 00 00 00 3F")
        // Heel and toe are laid out like a knob turn (SetP18ModelParamHeelValue / ToeValue).
        let heel = Message.request(.paramHeel, [0, BlockSlot.fx(2).wireItem, 1, 0x3F10_0001, Float(0.25).bitPattern])
        #expect(heel.hex == "06 00 0A 40 01 08 00 2E 00 00 00 00 05 00 00 00 01 00 00 00 01 00 10 3F 00 00 80 3E")
        // Assigning EXP 2 (SetP18ModelParamControllerAssignment): 0, item, 0, parameter, controller.
        let assign = Message.request(.paramController, [0, BlockSlot.fx(2).wireItem, 0, 0x3F10_0001, 2])
        #expect(assign.hex == "06 00 0A 40 01 08 00 30 00 00 00 00 05 00 00 00 00 00 00 00 01 00 10 3F 02 00 00 00")
        let bypass = Message.request(.bypass, [0, BlockSlot.fx(1).wireItem, 1])
        #expect(bypass.hex == "04 00 0A 40 01 08 00 13 00 00 00 00 04 00 00 00 01 00 00 00")
        let store = Message.request(.presetSet, [PresetLocation(set: 7, preset: 63)!.wireValue],
                                    body: BodyBuilder().body.bytes)
        #expect(store.bytes.count == 4108)
        #expect(store.bytes.prefix(12).hexString == "02 04 0A 40 01 08 00 02 3F 00 07 00")
        #expect(Framing.packets(for: store).count == 69)
    }
}
