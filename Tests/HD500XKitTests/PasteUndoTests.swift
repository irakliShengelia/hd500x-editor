import Testing
@testable import HD500XKit

@Suite("Undoing a paste")
struct PasteUndoTests {
    func preset(_ name: String) throws -> PresetBody {
        var body = try PresetBody(bytes: [UInt8](repeating: 0, count: PresetLayout.size))
        body.setName(name)
        return body
    }

    @Test("A stored preset in a step is put back alongside the sound it replaced")
    func slotWithSound() throws {
        let slot = LiveValue.slot(PresetLocation(set: 7, preset: 63)!, try preset("New Tone"))
        let sound = LiveValue.body(try preset("Playing"))
        let step = UndoStep(name: "Paste", values: [slot, .name("Before"), sound], key: nil, time: .now)
        let restoration = step.restoration
        #expect(restoration.count == 2)
        #expect(restoration.first == slot)
        guard case .body(let body)? = restoration.last else { Issue.record("no sound"); return }
        #expect(body.name == "Before")
    }

    @Test("A stored preset isn't part of the sound playing")
    func notInSound() throws {
        var body = try preset("Playing")
        let slot = LiveValue.slot(PresetLocation(set: 0, preset: 0)!, try preset("Other"))
        slot.apply(to: &body)
        #expect(body.name == "Playing")
        #expect(slot.current(in: body) == nil)
        #expect(slot.target != LiveValue.slot(PresetLocation(set: 0, preset: 1)!, body).target)
    }
}
