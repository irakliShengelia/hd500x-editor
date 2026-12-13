import Foundation
import HD500XKit

/// Undo and redo for the sound playing now. `UndoHistory` (in the kit) keeps the steps; this puts
/// their values back on the pedal through the same calls the edits used.
extension PedalStore {
    var undoName: String? { history.undoName }
    var redoName: String? { history.redoName }
    var canUndo: Bool { canEdit && !history.undoSteps.isEmpty }
    var canRedo: Bool { canEdit && !history.redoSteps.isEmpty }

    /// Notes the value an edit is about to replace. `key` merges repeated moves of one control.
    func recordUndo(_ before: LiveValue?, name: String, key: String? = nil) {
        guard !isRestoring, let before else { return }
        history.record(before, name: name, key: key)
    }

    /// The value `value`'s target has now, for recording before it changes.
    func currentValue(_ value: LiveValue) -> LiveValue? {
        if case .slot(let location, _) = value { return stored[location].map { .slot(location, $0) } }
        return live.flatMap { value.current(in: $0) }
    }

    /// Makes everything until `endUndoGroup` one step (an agent's tool call, a revert of one knob).
    func beginUndoGroup(_ name: String) { history.beginGroup(name) }
    func endUndoGroup() { history.endGroup() }

    /// Forgets the history: the pedal switched presets, or the edits belong to another connection.
    func clearUndo() { history.clear() }

    /// `fromAgent`: an AI agent asked, so the window needn't be showing the sound playing now.
    @discardableResult
    func undo(fromAgent: Bool = false) -> String? {
        guard fromAgent ? canEditLive : canEdit, let step = history.popUndo() else { return nil }
        history.didUndo(restore(step))
        logText("Undid \(step.name)")
        return step.name
    }

    @discardableResult
    func redo(fromAgent: Bool = false) -> String? {
        guard fromAgent ? canEditLive : canEdit, let step = history.popRedo() else { return nil }
        history.didRedo(restore(step))
        logText("Redid \(step.name)")
        return step.name
    }

    /// Puts a step's values back and returns the step that reverses it.
    private func restore(_ step: UndoStep) -> UndoStep {
        // Skip anything that's gone since (a block that changed model on the pedal).
        let values = step.restoration.filter { currentValue($0) != nil }
        let opposite = values.reversed().compactMap(currentValue)
        isRestoring = true
        defer { isRestoring = false }
        for value in values { apply(value) }
        return UndoStep(name: step.name, values: opposite, time: .distantPast)
    }

    private func apply(_ value: LiveValue) {
        switch value {
        case let .parameter(slot, id, field, raw):
            if field != .value {
                setPedalPosition(slot, id: id, field: field, value: Float(bitPattern: raw))
            } else if Parameter(id: id, rawValue: raw, heel: 0, toe: 0, controller: 0).isInteger {
                agentSetInteger(slot, id: id, value: Int32(bitPattern: raw))
            } else {
                setParameter(slot, id: id, value: Float(bitPattern: raw))
            }
        case let .controller(slot, id, controller):
            setController(slot, id: id, controller: controller)
        case let .active(slot, on):
            setActive(slot, on)
        case let .footswitch(slot, footswitch):
            setFootswitch(slot, footswitch)
        case let .cab(slot, setting, value):
            setCabSetting(slot, setting, value: value)
        case let .name(name):
            replaceLive(renamedTo: name)
        case let .tempo(bpm):
            setTempo(bpm)
        case let .slot(location, body):
            storeForUndo(body, at: location)
        case let .body(body):
            replaceLive(with: body)
        }
    }
}
