import Foundation
import Testing
@testable import HD500XKit

@Suite("Undo history")
struct UndoTests {
    let start = Date(timeIntervalSinceReferenceDate: 0)
    func drive(_ raw: UInt32) -> LiveValue { .parameter(.ampA, id: 0x3F10_0000, field: .value, raw: raw) }

    @Test func draggingOneKnobIsOneStep() {
        var history = UndoHistory()
        history.record(drive(1), name: "DRIVE", key: "drive", at: start)
        history.record(drive(2), name: "DRIVE", key: "drive", at: start.addingTimeInterval(1))
        history.record(drive(3), name: "DRIVE", key: "drive", at: start.addingTimeInterval(2))   // still moving
        #expect(history.undoSteps.count == 1)
        #expect(history.undoSteps[0].values == [drive(1)])                                     // where it started
        history.record(drive(4), name: "DRIVE", key: "drive", at: start.addingTimeInterval(10)) // a new move later
        history.record(.active(.fx(1), true), name: "FX 1 Off", at: start.addingTimeInterval(10.1))
        #expect(history.undoSteps.map(\.name) == ["DRIVE", "DRIVE", "FX 1 Off"])
    }

    @Test func groupsAreOneStepAndKeepFirstValues() {
        var history = UndoHistory()
        history.beginGroup("AI Change")
        history.record(drive(1), name: "DRIVE")
        history.beginGroup("inner")
        history.record(drive(2), name: "DRIVE")
        history.record(.cab(.cabA, .mic, 3), name: "MIC")
        history.endGroup()
        #expect(history.undoSteps.isEmpty)            // still open
        history.endGroup()
        #expect(history.undoSteps.count == 1)
        let step = history.undoSteps[0]
        #expect(step.name == "AI Change")
        #expect(step.values == [drive(1), .cab(.cabA, .mic, 3)])
        #expect(step.restoration == [.cab(.cabA, .mic, 3), drive(1)])  // last change first
        history.beginGroup("nothing")
        history.endGroup()
        #expect(history.undoSteps.count == 1)         // an empty group adds no step
    }

    @Test func aWholeSoundCoversTheRest() throws {
        var b = BodyBuilder()
        b.block(.ampA, model: 0x0007_0001, lane: 7, params: [(0x3F10_0000, 0.5)])
        let taken = b.body   // DRIVE is 0.5 in the sound taken
        var step = UndoStep(name: "Model", values: [drive(Float(0.25).bitPattern)])
        step.add(.body(taken))
        step.add(drive(9))   // after the sound was taken: covered by it
        guard case .body(let restored)? = step.restoration.first else { Issue.record("no sound"); return }
        #expect(step.restoration.count == 1)
        #expect(restored.rawValue(.ampA, id: 0x3F10_0000) == Float(0.25).bitPattern)   // the earlier change undone too
        #expect(UndoStep(name: "x", values: [.body(taken)]).restoration == [.body(taken)])
    }

    @Test func undoThenRedoThenNewEditDropsRedo() {
        var history = UndoHistory()
        history.record(drive(1), name: "DRIVE", key: "drive", at: start)
        let popped = history.popUndo()
        let step = try! #require(popped)
        history.didUndo(UndoStep(name: step.name, values: [drive(5)]))
        #expect(history.undoName == nil && history.redoName == "DRIVE")
        let poppedRedo = history.popRedo()
        let again = try! #require(poppedRedo)
        history.didRedo(UndoStep(name: again.name, values: [drive(1)]))
        #expect(history.undoName == "DRIVE" && history.redoName == nil)
        if let last = history.popUndo() { history.didUndo(last) }
        history.record(.active(.fx(2), false), name: "FX 2 On")
        #expect(history.redoName == nil)               // a new edit ends the redo chain
        history.clear()
        #expect(history.undoName == nil)
    }

    @Test func valuesReadBackFromABody() throws {
        var b = BodyBuilder()
        b.block(.fx(3), model: 0x0202_0001, lane: 3, on: false, params: [(0x3F10_0000, 0.25)])
        b.bytes[PresetBody.offset(of: .fx(3)) + 9] = 10
        let body = b.body
        #expect(LiveValue.parameter(.fx(3), id: 0x3F10_0000, field: .value, raw: 0).current(in: body)
                == .parameter(.fx(3), id: 0x3F10_0000, field: .value, raw: Float(0.25).bitPattern))
        #expect(LiveValue.parameter(.fx(3), id: ParameterID.tempoSync, field: .value, raw: 0).current(in: body)
                == .parameter(.fx(3), id: ParameterID.tempoSync, field: .value, raw: 10))
        #expect(LiveValue.active(.fx(3), true).current(in: body) == .active(.fx(3), false))
        #expect(LiveValue.parameter(.fx(3), id: 0x3F10_0009, field: .value, raw: 0).current(in: body) == nil)
    }
}

@Suite("Undo of edits made on the pedal")
struct PedalUndoTests {
    @Test func pedalEventsSayWhatTheyReplace() throws {
        var b = BodyBuilder()
        b.block(.fx(2), model: 0x0202_0001, lane: 3, on: true, params: [(0x3F10_0000, 0.25)])
        let body = b.body
        let knob = PODEvent.parameterChanged(field: .value, slot: .fx(2), item: 5, parameterID: 0x3F10_0000, value: 0.75)
        #expect(LiveValue.replaced(by: knob, in: body)
                == .parameter(.fx(2), id: 0x3F10_0000, field: .value, raw: Float(0.25).bitPattern))
        #expect(LiveValue.replaced(by: .bypassChanged(slot: .fx(2), item: 5, on: false), in: body) == .active(.fx(2), true))
        // TEMPO SYNC moves knobs the pedal doesn't report: keep the whole sound.
        let sync = PODEvent.parameterChanged(field: .value, slot: .fx(2), item: 5, parameterID: ParameterID.tempoSync,
                                             value: Float(bitPattern: 10))
        #expect(LiveValue.replaced(by: sync, in: body) == .body(body))
        // A model change keeps the whole sound, unless the model is the same.
        #expect(LiveValue.replaced(by: .modelChanged(slot: .fx(2), item: 5, modelType: 0x0202_0002), in: body) == .body(body))
        #expect(LiveValue.replaced(by: .modelChanged(slot: .fx(2), item: 5, modelType: 0x0202_0001), in: body) == nil)
        #expect(LiveValue.replaced(by: .presetSelected(3), in: body) == nil)
    }

    @Test func windowAgentAndPedalShareKnobKeys() {
        #expect(LiveValue.knobKey(.ampA, 7) == LiveValue.knobKey(.ampA, 7, .value))
        #expect(LiveValue.knobKey(.ampA, 7, .heel) != LiveValue.knobKey(.ampA, 7))
    }
}
