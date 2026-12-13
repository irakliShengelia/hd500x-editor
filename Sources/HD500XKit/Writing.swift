import Foundation

// Writing to the pedal. The messages are the ones Line 6's own editor (POD HD500X Edit 2.27) sends:
//   knob        0x2D  0, item, valueType (1 float, 0 int), parameterID, value   (no reply)
//   heel / toe  0x2E / 0x2F  same layout as a knob                              (no reply)
//   pedal       0x30  0, item, 0, parameterID, controller (0 none, 1 EXP 1, 2 EXP 2)
//   tempo sync  0x14  0, item, note (0 off, 2–20)   SYNC RIGHT 0x31, same   (no reply)
//   footswitch  0x32  0, item, switch (0 none, 1–8 FS1–FS8, 9 toe)           (no reply)
//   on/off      0x13  0, item, on                                           (no reply)
//   model       0x11  0, item, modelType                                    (no reply)
//   select      0x27  preset; then 0x20 0, 9, set and 0x20 0, 8, preset
//   preset      0x02  destination, 4096-byte body  →  0x03 status (0 = done)
// Destination 0xFFFFFFFF replaces only the sound now playing; (set << 16) | preset stores to a slot.

public enum WriteError: Error, Equatable, CustomStringConvertible {
    /// The pedal answered a preset write with a non-zero status.
    case refused(status: Int32)
    /// No answer to a preset write after several tries.
    case unconfirmed
    /// The slot read back differently from what was written.
    case verifyFailed(location: PresetLocation, differingBytes: Int, firstOffset: Int)
    /// The block has no parameter with that id.
    case noSuchParameter(slot: BlockSlot, id: UInt32)
    /// Cab settings belong to Cab A or Cab B.
    case notACab(BlockSlot)
    /// A setlist's name read back differently from what was written.
    case setlistNameNotStored(set: Int, readBack: String)

    public var description: String {
        switch self {
        case .refused(let status): return "the pedal refused the write (status \(status))"
        case .unconfirmed: return "the pedal didn't confirm the write"
        case let .verifyFailed(location, count, first):
            return "\(location) read back with \(count) byte(s) different, first at 0x\(String(first, radix: 16))"
        case let .noSuchParameter(slot, id):
            return "\(slot) has no parameter 0x\(String(id, radix: 16, uppercase: true))"
        case .notACab(let slot):
            return "\(slot) isn't a cab"
        case let .setlistNameNotStored(set, readBack):
            return "setlist \(set + 1) read back as “\(readBack)”"
        }
    }
}

extension PresetBody {
    /// Sets a parameter's stored value (the raw 32 bits). Returns false if the block has no such parameter.
    @discardableResult
    public mutating func setParameter(_ slot: BlockSlot, id: UInt32, rawValue: UInt32) -> Bool {
        if ParameterID.isSyncNote(id) {
            bytes[Self.offset(of: slot) + (id == ParameterID.tempoSync ? PresetLayout.blockSyncNote
                                                                     : PresetLayout.blockSecondSyncNote)] = UInt8(clamping: rawValue)
            return true
        }
        guard let o = parameterOffset(slot, id: id) else { return false }
        bytes.setU32LE(rawValue, at: o + 4)
        return true
    }

    /// Sets where a knob sits with its expression pedal at heel or toe. Returns false if the block
    /// has no such parameter. (`.value` sets the knob itself, as a float.)
    @discardableResult
    public mutating func setParameter(_ slot: BlockSlot, id: UInt32, field: PODEvent.ParameterField, value: Float) -> Bool {
        guard let o = parameterOffset(slot, id: id) else { return false }
        bytes.setU32LE(value.bitPattern, at: o + (field == .value ? 4 : field == .heel ? 8 : 12))
        return true
    }

    /// Makes a knob follow an expression pedal: 0 none, 1 EXP 1, 2 EXP 2.
    @discardableResult
    public mutating func setController(_ slot: BlockSlot, id: UInt32, controller: UInt8) -> Bool {
        guard let o = parameterOffset(slot, id: id) else { return false }
        bytes[o + 16] = controller
        return true
    }

    /// A parameter's stored value, heel or toe as raw bits (TEMPO SYNC: its note number), or nil
    /// if the block has no such parameter.
    public func rawValue(_ slot: BlockSlot, id: UInt32, field: PODEvent.ParameterField = .value) -> UInt32? {
        if ParameterID.isSyncNote(id) {
            guard field == .value else { return nil }
            return UInt32(bytes[Self.offset(of: slot) + (id == ParameterID.tempoSync ? PresetLayout.blockSyncNote
                                                                                    : PresetLayout.blockSecondSyncNote)])
        }
        guard let o = parameterOffset(slot, id: id) else { return nil }
        return bytes.u32LE(at: o + (field == .value ? 4 : field == .heel ? 8 : 12))
    }

    /// Which expression pedal a parameter follows (0 none, 1 EXP 1, 2 EXP 2), or nil if there's no such parameter.
    public func controller(_ slot: BlockSlot, id: UInt32) -> UInt8? {
        parameterOffset(slot, id: id).map { bytes[$0 + 16] }
    }

    /// Offset of a parameter's 20-byte record (id, value, heel, toe, controller).
    func parameterOffset(_ slot: BlockSlot, id: UInt32) -> Int? {
        let base = Self.offset(of: slot)
        for p in 0..<PresetLayout.paramCount {
            let o = base + PresetLayout.blockParams + p * PresetLayout.paramStride
            if bytes.u32LE(at: o) == id { return o }
        }
        return nil
    }

    public mutating func setActive(_ slot: BlockSlot, _ on: Bool) {
        bytes[Self.offset(of: slot) + PresetLayout.blockActive] = on ? 1 : 0
    }

    /// Which footswitch turns the block on and off: 0 none, 1–8 FS1–FS8, 9 the EXP toe switch.
    public mutating func setFootswitch(_ slot: BlockSlot, _ footswitch: UInt8) {
        bytes[Self.offset(of: slot) + PresetLayout.blockFootswitch] = footswitch
    }

    /// The name as the pedal can show it: printable ASCII, at most 16 characters.
    public static func storableName(_ name: String) -> String {
        let ascii = name.unicodeScalars.map { (0x20...0x7E).contains($0.value) ? Character($0) : "?" }
        return String(String(ascii).trimmingCharacters(in: .whitespaces).prefix(PresetLayout.nameLength))
    }

    /// Renames the preset: 16 characters padded with spaces, as the pedal stores names.
    public mutating func setName(_ name: String) {
        let text = Array(Self.storableName(name).utf8)
        for i in 0..<PresetLayout.nameLength {
            bytes[PresetLayout.name + i] = i < text.count ? text[i] : 0x20
        }
    }
}

extension PresetBody {
    /// Bytes that change as you play rather than as you edit: each block's on/off switch, and the
    /// pedal positions kept at 0xC30–0xC33 (0xC32 follows the expression pedal, 0–127).
    static let playStateOffsets: Set<Int> = Set(BlockSlot.bodyOrder.map { offset(of: $0) + PresetLayout.blockActive })
        .union(0xC30...0xC33)

    /// True when storing `self` over `other` would change nothing but switch states and pedal
    /// positions, i.e. there are no edits worth saving.
    public func hasSameSettings(as other: PresetBody) -> Bool {
        for i in 0..<PresetLayout.size where bytes[i] != other.bytes[i] && !Self.playStateOffsets.contains(i) {
            return false
        }
        return true
    }
}

extension POD {
    /// Turns a knob in the sound now playing, as if turned on the pedal. Nothing is stored until saved.
    public func setParameter(_ slot: BlockSlot, id: UInt32, value: Float) throws {
        precondition(!ParameterID.isSyncNote(id), "TEMPO SYNC takes a note number: use setParameter(_:id:intValue:)")
        try transport.send(.request(.paramValue, [0, slot.wireItem, 1, id, value.bitPattern]))
    }

    /// Sets the tempo of the sound playing now, as Line 6's editor does from its TAP button
    /// (`L6GBCIComm::SetSysParam`: `0x16 [0, 1, 0x17, BPM as a float]`, no reply). Kept in the
    /// sound like a knob: save to keep it.
    public func setTempo(_ bpm: Float) throws {
        try transport.send(.request(.presetSetting, [0, 1, Tempo.settingID, Tempo.clamped(bpm).bitPattern]))
    }

    /// Renames a setlist, at once and for good (setlist names aren't part of any preset, so there's
    /// nothing to save). The name is read back to check it; returns it as stored.
    @discardableResult
    public func renameSet(_ set: Int, to name: String) throws -> String {
        let bytes = SetlistName.bytes(SetlistName.storable(name))
        try writeSetNameBytes(set, bytes)
        return SetlistName.text(of: bytes)
    }

    /// Writes a setlist name's 16 bytes as given (to put back exactly what `readSetNameBytes` read):
    /// `0x2A [set u32][name 16 bytes]`, answered by `0x2B`. Reads the name back to check it.
    public func writeSetNameBytes(_ set: Int, _ bytes: [UInt8]) throws {
        precondition((0..<PresetLocation.setCount).contains(set) && bytes.count == SetlistName.length)
        do {
            _ = try transport.request(.request(.renameSet, [UInt32(set)], body: bytes), timeout: 1.5) {
                $0.command == .renameSetAck
            }
        } catch TransportError.timeout {
            // Reading the name back below says whether it took.
        }
        let stored = try readSetNameBytes(set)
        guard stored == bytes else {
            throw WriteError.setlistNameNotStored(set: set, readBack: SetlistName.text(of: stored))
        }
    }

    /// Sets which footswitch turns a block on and off (0 none, 1–8 FS1–FS8, 9 the EXP toe switch),
    /// as Line 6's editor does from its footswitch panel.
    public func setFootswitch(_ slot: BlockSlot, _ footswitch: UInt8) throws {
        try transport.send(.request(.footswitchAssign, [0, slot.wireItem, UInt32(footswitch)]))
    }

    /// Sets where a knob sits with its expression pedal at heel (`.heel`) or toe (`.toe`), as Line 6's
    /// editor does (`0x2E` / `0x2F`, laid out like a knob turn). `.value` turns the knob itself.
    public func setParameter(_ slot: BlockSlot, id: UInt32, field: PODEvent.ParameterField, value: Float) throws {
        let command: Command = field == .value ? .paramValue : field == .heel ? .paramHeel : .paramToe
        try transport.send(.request(command, [0, slot.wireItem, 1, id, value.bitPattern]))
    }

    /// Makes a knob follow an expression pedal (0 none, 1 EXP 1, 2 EXP 2) in the sound now playing.
    public func setController(_ slot: BlockSlot, id: UInt32, controller: UInt8) throws {
        try transport.send(.request(.paramController, [0, slot.wireItem, 0, id, UInt32(controller)]))
    }

    /// Sets an integer parameter (ids 0x3F0018nn, e.g. The harmonizer's KEY) in the sound now playing.
    public func setParameter(_ slot: BlockSlot, id: UInt32, intValue: Int32) throws {
        if ParameterID.isSyncNote(id) {
            // TEMPO SYNC is a header setting with its own message (`SetP18ModelParamActualValue`).
            let command: Command = id == ParameterID.tempoSync ? .tempoSync : .syncRight
            try transport.send(.request(command, [0, slot.wireItem, UInt32(clamping: max(0, intValue))]))
            return
        }
        try transport.send(.request(.paramValue, [0, slot.wireItem, 0, id, UInt32(bitPattern: intValue)]))
    }

    /// Switches a block on or off in the sound now playing.
    ///
    /// Only send a change: the pedal treats "on" for a block that's already on as a toggle and
    /// switches it off ("off" for a block that's off does nothing). Line 6's editor only sends changes.
    public func setBlockActive(_ slot: BlockSlot, _ on: Bool) throws {
        try transport.send(.request(.bypass, [0, slot.wireItem, on ? 1 : 0]))
    }

    /// Changes a block's model in the sound now playing. The pedal resets its parameters to the new
    /// model's defaults, so read the edit buffer again afterwards.
    public func setModel(_ slot: BlockSlot, modelType: UInt32) throws {
        try transport.send(.request(.modelChange, [0, slot.wireItem, modelType]))
    }

    /// Switches the pedal to a stored preset, as Line 6's editor does: `0x27 preset`, then global
    /// settings 9 (setlist) and 8 (preset). Unsaved edits to the sound playing now are discarded.
    public func select(_ location: PresetLocation) throws {
        try transport.send(.request(.presetChange, [UInt32(location.preset)]))
        try transport.send(.request(.globalWrite, [0, 9, UInt32(location.set)]))
        try transport.send(.request(.globalWrite, [0, 8, UInt32(location.preset)]))
    }

    /// Replaces the sound now playing with `body`. Nothing is stored; selecting a preset discards it.
    public func loadIntoEditBuffer(_ body: PresetBody) throws {
        try writeBody(body, to: Message.editBuffer)
    }

    /// Stores `body` in a preset slot, replacing what's there.
    ///
    /// The slot's current contents are read first and saved in `directory` (returned), so the
    /// replacement can be undone with `store(_:at:keepingPreviousIn:)` again. After writing, the slot
    /// is read back and compared byte for byte.
    @discardableResult
    public func store(_ body: PresetBody, at location: PresetLocation,
                      keepingPreviousIn directory: URL) throws -> URL {
        let previous = try readPreset(at: location)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let stamp = ISO8601DateFormatter.string(from: Date(), timeZone: .current,
                                                formatOptions: [.withFullDate, .withTime, .withDashSeparatorInDate])
        let file = directory.appendingPathComponent("s\(location.set + 1)-\(location.bankName) \(stamp).bin")
        try Data(previous.bytes).write(to: file, options: .withoutOverwriting)
        try storeVerified(body, at: location)
        return file
    }

    /// Writes `body` to a preset slot and reads it back, throwing if a byte differs. Keeping what it
    /// replaces is the caller's job (`store(_:at:keepingPreviousIn:)`, or a backup taken first).
    public func storeVerified(_ body: PresetBody, at location: PresetLocation) throws {
        try writeBody(body, to: location.wireValue)
        let stored = try readPreset(at: location)
        let differing = zip(stored.bytes, body.bytes).enumerated().filter { $0.element.0 != $0.element.1 }.map(\.offset)
        if let first = differing.first {
            throw WriteError.verifyFailed(location: location, differingBytes: differing.count, firstOffset: first)
        }
    }

    /// Sends a preset body and waits for the pedal's 0x03 status, retrying like Line 6's editor does.
    private func writeBody(_ body: PresetBody, to destination: UInt32) throws {
        let message = Message.request(.presetSet, [destination], body: body.bytes)
        var failure = WriteError.unconfirmed
        for attempt in 0..<5 {
            if attempt > 0 { Thread.sleep(forTimeInterval: 0.2) }
            do {
                let ack = try transport.request(message, timeout: 2) {
                    $0.command == .presetSetAck && $0.payloadWordCount >= 1
                }
                let status = Int32(bitPattern: ack.word(0))
                if status == 0 { return }
                failure = .refused(status: status)
            } catch TransportError.timeout {
                failure = .unconfirmed
            }
        }
        throw failure
    }
}

public enum ParameterID {
    /// A block's TEMPO SYNC note: 0 off, 2–20 whole note … 1/64 triplet (block byte 9).
    public static let tempoSync: UInt32 = 0x3F20_0000
    /// Stereo Delay's SYNC RIGHT (block byte 10).
    public static let secondTempoSync: UInt32 = 0x3F20_0030
    /// The block's footswitch, as Line 6's editor names it (block byte 12).
    public static let footswitch: UInt32 = 0x3F20_0018

    public static func isSyncNote(_ id: UInt32) -> Bool { id == tempoSync || id == secondTempoSync }

    /// The whole numbers a parameter takes, where known: the harmonizer's KEY (12 keys), SHIFT
    /// (−8…8 scale steps) and SCALE (8 scales), and TEMPO SYNC's notes (0 off, 2–20).
    public static func integerRange(_ id: UInt32) -> ClosedRange<Int32>? {
        switch id {
        case 0x3F00_1801: return 0...11
        case 0x3F00_1802: return -8...8
        case 0x3F00_1803: return 0...7
        case tempoSync, secondTempoSync: return 0...20
        default: return nil
        }
    }
}
