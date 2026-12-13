import Foundation

/// One thing an edit changed in the sound playing now, holding the value to put back.
public enum LiveValue: Equatable, Sendable {
    case parameter(BlockSlot, id: UInt32, field: PODEvent.ParameterField, raw: UInt32)
    case controller(BlockSlot, id: UInt32, UInt8)
    case active(BlockSlot, Bool)
    case footswitch(BlockSlot, UInt8)
    case cab(BlockSlot, CabSetting, Float)
    case name(String)
    case tempo(Float)
    /// A stored preset (a paste into a slot): undone by storing the old one back. Not part of the
    /// sound playing, so `apply(to:)` and `current(in:)` leave it to the caller.
    case slot(PresetLocation, PresetBody)
    /// The whole sound: model changes, reverts and loaded files replace too much to undo piece by piece.
    case body(PresetBody)

    /// What the value belongs to: a step keeps only the first value it saw for each.
    public var target: String {
        switch self {
        case let .parameter(slot, id, field, _): return "p \(slot) \(id) \(field.rawValue)"
        case let .controller(slot, id, _): return "c \(slot) \(id)"
        case let .active(slot, _): return "a \(slot)"
        case let .footswitch(slot, _): return "f \(slot)"
        case let .cab(slot, setting, _): return "cab \(slot) \(setting)"
        case .name: return "name"
        case .tempo: return "tempo"
        case let .slot(location, _): return "slot \(location.set):\(location.preset)"
        case .body: return "body"
        }
    }

    public var isWholeSound: Bool { if case .body = self { return true } else { return false } }
    public var isStoredPreset: Bool { if case .slot = self { return true } else { return false } }

    /// Writes the value into `body`, as the pedal would store it.
    public func apply(to body: inout PresetBody) {
        switch self {
        case let .parameter(slot, id, field, raw):
            if field == .value {
                body.setParameter(slot, id: id, rawValue: raw)
            } else {
                body.setParameter(slot, id: id, field: field, value: Float(bitPattern: raw))
            }
        case let .controller(slot, id, controller): body.setController(slot, id: id, controller: controller)
        case let .active(slot, on): body.setActive(slot, on)
        case let .footswitch(slot, footswitch): body.setFootswitch(slot, footswitch)
        case let .cab(slot, setting, value): body.setCabSetting(setting, slot, value: value)
        case let .name(name): body.setName(name)
        case let .tempo(bpm): body.setTempo(bpm)
        case .slot: break
        case let .body(whole): body = whole
        }
    }

    /// What a change reported by the pedal (a knob turned or a switch pressed on it) is about to
    /// replace in `body`, for undo; nil for events that aren't edits. A TEMPO SYNC note or a model
    /// change takes the whole sound, since the pedal also moves knobs without saying so.
    public static func replaced(by event: PODEvent, in body: PresetBody) -> LiveValue? {
        let target: LiveValue
        switch event {
        case let .parameterChanged(field, slot?, _, id, _):
            if ParameterID.isSyncNote(id) { return .body(body) }
            target = .parameter(slot, id: id, field: field, raw: 0)
        case let .controllerChanged(slot?, _, id, _): target = .controller(slot, id: id, 0)
        case let .bypassChanged(slot?, _, _): target = .active(slot, false)
        case let .footswitchChanged(slot?, _, _): target = .footswitch(slot, 0)
        case let .presetSettingChanged(id, _, _):
            if id == Tempo.settingID { target = .tempo(0); break }
            guard let cab = CabSetting.from(settingID: id) else { return nil }
            target = .cab(cab.slot, cab.setting, 0)
        case let .modelChanged(slot?, _, type):
            return body.blocks.first { $0.slot == slot }?.modelType == type ? nil : .body(body)
        default: return nil
        }
        return target.current(in: body)
    }

    /// The key that merges repeated moves of one control into one undo step (the window, an AI
    /// agent and the pedal use the same keys, so a knob turned by both is still one step).
    public static func knobKey(_ slot: BlockSlot, _ id: UInt32, _ field: PODEvent.ParameterField = .value) -> String {
        "\(slot) \(id) \(field.rawValue)"
    }

    /// The same target's value in `body`, or nil if it isn't there (e.g. the block's model changed).
    public func current(in body: PresetBody) -> LiveValue? {
        switch self {
        case let .parameter(slot, id, field, _):
            return body.rawValue(slot, id: id, field: field).map { .parameter(slot, id: id, field: field, raw: $0) }
        case let .controller(slot, id, _):
            return body.controller(slot, id: id).map { .controller(slot, id: id, $0) }
        case let .active(slot, _):
            return body.blocks.first { $0.slot == slot }.map { .active(slot, $0.isActive) }
        case let .footswitch(slot, _):
            return body.blocks.first { $0.slot == slot }.map { .footswitch(slot, $0.footswitch) }
        case let .cab(slot, setting, _):
            return body.cabSetting(setting, slot).map { .cab(slot, setting, $0) }
        case .name:
            return .name(body.name)
        case .tempo:
            return .tempo(body.tempo)
        case .slot:
            return nil
        case .body:
            return .body(body)
        }
    }
}

/// An undoable edit: what to put back, in the order it was first changed.
public struct UndoStep: Equatable, Sendable {
    public var name: String
    public var values: [LiveValue]
    /// Edits with the same key in quick succession (one knob being dragged) make one step.
    public var key: String?
    public var time: Date

    public init(name: String, values: [LiveValue], key: String? = nil, time: Date = Date()) {
        self.name = name
        self.values = values
        self.key = key
        self.time = time
    }

    /// Keeps the first value seen for each target: that's what the step started from.
    public mutating func add(_ value: LiveValue) {
        guard !values.contains(where: { $0.target == value.target }) else { return }
        values.append(value)
    }

    /// What to put back, last change first. If the step replaced the whole sound, that's one
    /// sound: the one taken then, with anything the step changed before it put back too.
    /// Stored presets the step replaced come first.
    public var restoration: [LiveValue] {
        let slots = values.filter(\.isStoredPreset).reversed()
        let sound = values.filter { !$0.isStoredPreset }
        guard let i = sound.firstIndex(where: \.isWholeSound), case .body(var body) = sound[i] else {
            return slots + sound.reversed()
        }
        for value in sound[..<i].reversed() { value.apply(to: &body) }
        return slots + [.body(body)]
    }
}

/// Undo and redo for the sound playing now: steps record what they replaced; undoing one puts
/// that back and records what it replaced in turn, for redo.
public struct UndoHistory: Sendable {
    public static let limit = 100
    /// Moves of the same control closer together than this are one step.
    public static let coalescingWindow: TimeInterval = 1.5

    public private(set) var undoSteps: [UndoStep] = []
    public private(set) var redoSteps: [UndoStep] = []
    private var group: UndoStep?
    private var depth = 0

    public init() {}

    public var undoName: String? { undoSteps.last?.name }
    public var redoName: String? { redoSteps.last?.name }

    /// Notes the value an edit is about to replace. `key` merges repeated moves of one control.
    public mutating func record(_ before: LiveValue, name: String, key: String? = nil, at now: Date = Date()) {
        if group != nil {
            group!.add(before)
            return
        }
        if let key, let last = undoSteps.last, last.key == key, redoSteps.isEmpty,
           now.timeIntervalSince(last.time) < Self.coalescingWindow {
            undoSteps[undoSteps.count - 1].time = now
            return
        }
        push(UndoStep(name: name, values: [before], key: key, time: now))
    }

    /// Makes everything until the matching `endGroup` one step. Groups nest; the outer name wins.
    public mutating func beginGroup(_ name: String) {
        depth += 1
        if depth == 1 { group = UndoStep(name: name, values: [], key: nil, time: Date()) }
    }

    public mutating func endGroup() {
        guard depth > 0 else { return }
        depth -= 1
        guard depth == 0, let finished = group else { return }
        group = nil
        if !finished.values.isEmpty { push(finished) }
    }

    public mutating func clear() {
        undoSteps = []
        redoSteps = []
    }

    /// Takes the step to undo; give `didUndo` the step that reverses it once it's applied.
    public mutating func popUndo() -> UndoStep? { undoSteps.popLast() }
    public mutating func popRedo() -> UndoStep? { redoSteps.popLast() }

    public mutating func didUndo(_ reverse: UndoStep) { redoSteps.append(reverse) }
    public mutating func didRedo(_ reverse: UndoStep) { append(reverse) }

    private mutating func push(_ step: UndoStep) {
        append(step)
        redoSteps = []
    }

    private mutating func append(_ step: UndoStep) {
        undoSteps.append(step)
        if undoSteps.count > Self.limit { undoSteps.removeFirst(undoSteps.count - Self.limit) }
    }
}
