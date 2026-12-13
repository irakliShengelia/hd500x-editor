import Foundation

/// Something the pedal reported without being asked (a change made on its own panel).
/// Layouts confirmed against an HD500X's pushed messages (client byte 0).
public enum PODEvent: Equatable, CustomStringConvertible, Sendable {
    public enum ParameterField: String, Sendable { case value, heel, toe }

    /// A block's model changed (e.g. scrolling cabs). Wire items: 0 Amp A, 1 Cab A, 2 Amp B, 3 Cab B, 4–11 FX1–8.
    case modelChanged(slot: BlockSlot?, item: UInt32, modelType: UInt32)
    /// A block was switched on or off (footswitch or panel).
    case bypassChanged(slot: BlockSlot?, item: UInt32, on: Bool)
    /// A knob moved. The six panel knobs report as Amp A parameters.
    case parameterChanged(field: ParameterField, slot: BlockSlot?, item: UInt32, parameterID: UInt32, value: Float)
    /// A knob was assigned to an expression pedal (0 none, 1 EXP 1, 2 EXP 2).
    case controllerChanged(slot: BlockSlot?, item: UInt32, parameterID: UInt32, controller: UInt8)
    /// A block was given another footswitch (0 none, 1–8 FS1–FS8, 9 EXP toe switch).
    case footswitchChanged(slot: BlockSlot?, item: UInt32, footswitch: UInt8)
    /// A preset-level setting changed (cab settings arrive in a burst after a cab model change).
    case presetSettingChanged(settingID: UInt32, isFloat: Bool, raw: UInt32)
    /// Expression pedal moved; position 0…1 in 1/255 steps.
    case expressionPedal(pedal: UInt32, position: Float)
    /// First message of a preset change on the pedal.
    case presetChangeStarted
    /// 0-based setlist now selected.
    case setlistSelected(Int)
    /// 0-based preset index now selected (0 = 1A … 63 = 16D).
    case presetSelected(Int)
    /// The full preset the pedal switched to (it pushes the whole body after a preset change).
    case presetLoaded(PresetBody)
    case presetSavedOnPedal
    case other(Message)

    public init(_ m: Message) {
        let words = m.payloadWordCount
        switch m.command {
        case .modelChange? where words >= 3:
            self = .modelChanged(slot: BlockSlot(wireItem: m.word(1)), item: m.word(1), modelType: m.word(2))
        case .bypass? where words >= 3:
            self = .bypassChanged(slot: BlockSlot(wireItem: m.word(1)), item: m.word(1), on: m.word(2) > 0)
        case .paramValue?, .paramHeel?, .paramToe?:
            guard words >= 5 else { self = .other(m); return }
            let field: ParameterField = m.command == .paramValue ? .value : (m.command == .paramHeel ? .heel : .toe)
            self = .parameterChanged(field: field, slot: BlockSlot(wireItem: m.word(1)), item: m.word(1),
                                     parameterID: m.word(3), value: m.float(4))
        case .paramController? where words >= 5:
            self = .controllerChanged(slot: BlockSlot(wireItem: m.word(1)), item: m.word(1), parameterID: m.word(3),
                                      controller: UInt8(truncatingIfNeeded: m.word(4)))
        case .tempoSync? where words >= 3, .syncRight? where words >= 3:
            // Reported like an integer parameter, so it flows through the same handling as KEY or SCALE.
            let id = m.command == .tempoSync ? ParameterID.tempoSync : ParameterID.secondTempoSync
            self = .parameterChanged(field: .value, slot: BlockSlot(wireItem: m.word(1)), item: m.word(1),
                                     parameterID: id, value: Float(bitPattern: m.word(2)))
        case .footswitchAssign? where words >= 3:
            self = .footswitchChanged(slot: BlockSlot(wireItem: m.word(1)), item: m.word(1),
                                      footswitch: UInt8(truncatingIfNeeded: m.word(2)))
        case .presetSetting? where words >= 4:
            self = .presetSettingChanged(settingID: m.word(2), isFloat: m.word(1) == 1, raw: m.word(3))
        case .expressionPedal? where words >= 3:
            self = .expressionPedal(pedal: m.word(1), position: m.float(2))
        case .presetChangeAlert?:
            self = .presetChangeStarted
        case .setChange? where words >= 1:
            self = .setlistSelected(Int(m.word(0)))
        case .presetChange? where words >= 1:
            self = .presetSelected(Int(m.word(0)))
        case .presetLoad?:
            if let body = try? PresetBody(bytes: Array(m.payload)) { self = .presetLoaded(body) } else { self = .other(m) }
        case .presetSavedOnPedal?:
            self = .presetSavedOnPedal
        default:
            self = .other(m)
        }
    }

    public var description: String {
        func place(_ slot: BlockSlot?, _ item: UInt32) -> String { slot.map { "\($0)" } ?? "item \(item)" }
        func hex(_ v: UInt32) -> String { "0x" + String(v, radix: 16, uppercase: true) }
        switch self {
        case let .modelChanged(slot, item, type):
            return "\(place(slot, item)): model → \(hex(type))"
        case let .bypassChanged(slot, item, on):
            return "\(place(slot, item)): \(on ? "on" : "off")"
        case let .parameterChanged(field, slot, item, id, value):
            let what = field == .value ? "" : " \(field.rawValue)"
            let isInteger = Parameter(id: id, rawValue: 0, heel: 0, toe: 0, controller: 0).isInteger
            let shown = isInteger ? "\(Int32(bitPattern: value.bitPattern))" : String(format: "%.3f", value)
            return "\(place(slot, item)): param \(hex(id))\(what) = \(shown)"
        case let .controllerChanged(slot, item, id, controller):
            return "\(place(slot, item)): param \(hex(id)) follows \(controller == 0 ? "no pedal" : "EXP \(controller)")"
        case let .footswitchChanged(slot, item, footswitch):
            return "\(place(slot, item)): footswitch \(footswitch)"
        case let .presetSettingChanged(id, isFloat, raw):
            let value = isFloat ? String(format: "%.3f", Float(bitPattern: raw)) : "\(Int32(bitPattern: raw))"
            return "preset setting \(hex(id)) = \(value)"
        case let .expressionPedal(pedal, position):
            return "EXP pedal \(pedal): \(String(format: "%.3f", position))"
        case .presetChangeStarted:
            return "preset change…"
        case .setlistSelected(let set):
            return "setlist \(set + 1) selected"
        case .presetSelected(let preset):
            return "preset \(preset / 4 + 1)\(["A", "B", "C", "D"][preset % 4]) selected"
        case .presetLoaded(let body):
            return "loaded \"\(body.name)\""
        case .presetSavedOnPedal:
            return "preset saved on the pedal"
        case .other(let m):
            return "unrecognised: \(m)"
        }
    }
}

/// High-level, read-only (for now) access to a connected POD HD500X.
/// Safe to share across threads: it holds no mutable state, and the transport serialises requests.
public final class POD: @unchecked Sendable {
    public let transport: USBTransport
    public var model: PODModel { transport.model }

    public init() throws {
        transport = try USBTransport()
    }

    public func close() { transport.close() }

    /// Receives changes the pedal pushes (knobs, switches, preset changes on the hardware).
    public func onEvent(_ handler: ((PODEvent) -> Void)?) {
        transport.setUnsolicitedHandler(handler.map { h in { h(PODEvent($0)) } })
    }

    /// The sound currently loaded on the pedal, including unsaved edits and footswitch states.
    public func readEditBuffer() throws -> PresetBody {
        try readPreset(wireLocation: Message.editBuffer)
    }

    /// A stored preset. Does not change what the pedal is playing.
    public func readPreset(at location: PresetLocation) throws -> PresetBody {
        try readPreset(wireLocation: location.wireValue)
    }

    /// Reads a global setting. On an HD500X, ids 0x00–0x02, 0x08, 0x09 and 0x0B–0x29 answer;
    /// 2 = reference pitch (Hz), 8 = current preset, 9 = current setlist.
    public func readGlobal(_ id: UInt32, timeout: TimeInterval = 2.5) throws -> UInt32 {
        let reply = try transport.request(.request(.globalRead, [id]), timeout: timeout) {
            $0.command == .globalValue && $0.payloadWordCount >= 3 && $0.word(1) == id
        }
        return reply.word(2)
    }

    /// Where the pedal is right now.
    public func currentLocation() throws -> PresetLocation? {
        let set = try readGlobal(9)
        let preset = try readGlobal(8)
        return PresetLocation(set: Int(set), preset: Int(preset))
    }

    /// Reads a setlist's name: `0x28 [set]` → `0x29 [set u32][name 16 bytes]`, space-padded.
    public func readSetName(_ set: Int) throws -> String {
        SetlistName.text(of: try readSetNameBytes(set))
    }

    /// A setlist name's 16 bytes as the pedal holds them (to put one back exactly).
    public func readSetNameBytes(_ set: Int) throws -> [UInt8] {
        let reply = try transport.request(.request(.setNameQuery, [UInt32(set)]), timeout: 1.5) {
            $0.command == .setName && $0.payloadWordCount >= 1 && $0.word(0) == UInt32(set)
        }
        let bytes = Array(reply.payload.dropFirst(4).prefix(SetlistName.length))
        return bytes + [UInt8](repeating: 0, count: SetlistName.length - bytes.count)
    }

    private func readPreset(wireLocation: UInt32) throws -> PresetBody {
        let query = Message.request(.presetQuery, [wireLocation])
        let isPreset: (Message) -> Bool = {
            $0.command == .presetLoad && $0.bytes.count == Message.headerSize + PresetLayout.size
        }
        let reply: Message
        do {
            reply = try transport.request(query, timeout: 3, until: isPreset)
        } catch TransportError.timeout {
            reply = try transport.request(query, timeout: 3, until: isPreset) // one retry, as the pedal can be busy
        }
        return try PresetBody(bytes: Array(reply.payload))
    }
}
