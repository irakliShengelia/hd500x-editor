import Foundation

/// A cab block's settings: the mic and five tone controls, one set per path (Cab A, Cab B).
///
/// They aren't in the cab block's parameter list (its records have id 0). The pedal and POD HD500X
/// Edit treat them as preset settings ("sys params"), sent and pushed as `0x16`
/// `[0, isFloat, setting, value]`. Setting numbers alternate A, B. Where they're stored in the
/// preset, from POD HD500X Edit's `L6X4E_Patch::GetSysParam`:
///
/// | setting   | number A/B | stored                                   |
/// |-----------|------------|------------------------------------------|
/// | MIC       | 0x34/0x35  | byte 0xFF8/0xFF9, 0–7                     |
/// | E.R.      | 0x32/0x33  | f32 0xD4C/0xD54                          |
/// | LOW CUT   | 0x57/0x58  | f32, value of the cab block's record 0   |
/// | RES LEVEL | 0x59/0x5A  | f32, record 1                            |
/// | THUMP     | 0x5B/0x5C  | f32, record 2                            |
/// | DECAY     | 0x5D/0x5E  | f32, record 3                            |
///
/// Checked against 1,026 cab blocks in a full backup: mics are 0–7 and every other value is 0–1.
public enum CabSetting: Int, CaseIterable, Sendable, CustomStringConvertible {
    case mic, earlyReflections, lowCut, resLevel, thump, decay

    /// The mic is one of 8 choices; the others are 0…1 like knobs.
    /// LOW CUT reads 20–500 Hz (POD HD500X Edit's cab panel gives it knob type 26); the rest 0–100 %.
    public var scale: KnobScale {
        self == .lowCut ? Units.knob(type: 26) : .percent
    }

    public var isMic: Bool { self == .mic }

    /// Number of mic choices.
    public static let micCount = 8

    /// Setting number for `0x16` messages.
    public func settingID(_ slot: BlockSlot) -> UInt32? {
        guard let path = slot.cabPath else { return nil }
        let a: UInt32
        switch self {
        case .mic: a = 0x34
        case .earlyReflections: a = 0x32
        case .lowCut: a = 0x57
        case .resLevel: a = 0x59
        case .thump: a = 0x5B
        case .decay: a = 0x5D
        }
        return a + UInt32(path)
    }

    /// The setting and cab a `0x16` setting number belongs to, if it's a cab setting.
    public static func from(settingID id: UInt32) -> (setting: CabSetting, slot: BlockSlot)? {
        for setting in allCases {
            for slot in [BlockSlot.cabA, .cabB] where setting.settingID(slot) == id { return (setting, slot) }
        }
        return nil
    }

    /// Byte offset in the preset body.
    func offset(_ slot: BlockSlot) -> Int? {
        guard let path = slot.cabPath else { return nil }
        switch self {
        case .mic: return 0xFF8 + path
        case .earlyReflections: return path == 0 ? 0xD4C : 0xD54
        case .lowCut, .resLevel, .thump, .decay:
            let record = rawValue - CabSetting.lowCut.rawValue
            return PresetBody.offset(of: slot) + PresetLayout.blockParams + record * PresetLayout.paramStride + 4
        }
    }

    /// Code of the setting's name in POD HD500X Edit's string table.
    var nameCode: String {
        switch self {
        case .mic: return "MIC_"
        case .earlyReflections: return "ER__"
        case .lowCut: return "DTRG"
        case .resLevel: return "DTLR"
        case .thump: return "DTLS"
        case .decay: return "DTC4"
        }
    }

    /// Plain name, used when POD HD500X Edit isn't installed.
    public var description: String {
        switch self {
        case .mic: return "MIC"
        case .earlyReflections: return "E.R."
        case .lowCut: return "LOW CUT"
        case .resLevel: return "RES LEVEL"
        case .thump: return "THUMP"
        case .decay: return "DECAY"
        }
    }

    /// Name for agents and command lines: "mic", "er", "low_cut", "res_level", "thump", "decay".
    public var key: String {
        switch self {
        case .mic: return "mic"
        case .earlyReflections: return "er"
        case .lowCut: return "low_cut"
        case .resLevel: return "res_level"
        case .thump: return "thump"
        case .decay: return "decay"
        }
    }
}

extension BlockSlot {
    /// 0 for Cab A, 1 for Cab B.
    public var cabPath: Int? {
        switch self {
        case .cabA: return 0
        case .cabB: return 1
        default: return nil
        }
    }
}

extension PresetBody {
    /// A cab setting: the mic number (0–7) for `.mic`, otherwise 0…1. Nil for blocks that aren't cabs.
    public func cabSetting(_ setting: CabSetting, _ slot: BlockSlot) -> Float? {
        guard let o = setting.offset(slot) else { return nil }
        return setting.isMic ? Float(bytes[o]) : bytes.f32LE(at: o)
    }

    /// All six settings of a cab, in `CabSetting` order.
    public func cabSettings(_ slot: BlockSlot) -> [(setting: CabSetting, value: Float)] {
        CabSetting.allCases.compactMap { s in cabSetting(s, slot).map { (s, $0) } }
    }

    @discardableResult
    public mutating func setCabSetting(_ setting: CabSetting, _ slot: BlockSlot, value: Float) -> Bool {
        guard let o = setting.offset(slot), value.isFinite else { return false }
        if setting.isMic {
            bytes[o] = UInt8(min(max(value.rounded(), 0), Float(CabSetting.micCount - 1)))
        } else {
            bytes.setU32LE(value.bitPattern, at: o)
        }
        return true
    }

    /// Mirrors a cab setting the pedal pushed. Other preset settings aren't mirrored (nil).
    mutating func applyPresetSetting(id: UInt32, isFloat: Bool, raw: UInt32) -> Bool? {
        if id == Tempo.settingID, isFloat {
            setTempo(Float(bitPattern: raw))
            return true
        }
        guard let (setting, slot) = CabSetting.from(settingID: id), isFloat != setting.isMic else { return nil }
        return setCabSetting(setting, slot, value: setting.isMic ? Float(raw) : Float(bitPattern: raw))
    }
}

extension POD {
    /// Changes a cab setting in the sound playing now, as POD HD500X Edit does
    /// (`L6GBCIComm::SetSysParam`: `0x16 [0, isFloat, setting, value]`, no reply).
    public func setCabSetting(_ setting: CabSetting, _ slot: BlockSlot, value: Float) throws {
        guard let id = setting.settingID(slot) else { throw WriteError.notACab(slot) }
        let words: [UInt32] = setting.isMic
            ? [0, 0, id, UInt32(min(max(value.rounded(), 0), Float(CabSetting.micCount - 1)))]
            : [0, 1, id, value.bitPattern]
        try transport.send(.request(.presetSetting, words))
    }
}
