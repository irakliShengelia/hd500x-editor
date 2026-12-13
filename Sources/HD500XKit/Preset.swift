import Foundation

// Layout of the 4096-byte preset body carried by PresetLoad (0x01) and PresetSet (0x02).
// Little-endian throughout. Source: docs/preset-format.md of github.com/linepix-idev/hd500-editor.
// Offsets not yet confirmed on this pedal are marked; `hd500x-probe dump` saves raw bodies to check them.
public enum PresetLayout {
    public static let size = 4096
    public static let name = 0x000
    public static let nameLength = 16
    public static let blocks = 0x028
    public static let blockStride = 0x100
    public static let blockCount = 12
    public static let settings = 0xC28
    public static let tempo = 0xD58          // float32, BPM
    public static let midiAssigns = 0xD84    // 14 × 6-byte records
    public static let input1Source = 0xFFE
    public static let input2Source = 0xFFF

    // Within a block
    public static let blockModelType = 0
    public static let blockPosition = 4
    public static let blockLane = 6
    public static let blockActive = 8
    public static let blockHoldsModel = 11
    public static let blockFootswitch = 12
    /// TEMPO SYNC's note value (0 off, 2…20 whole note to 1/64 triplet), and Stereo Delay's SYNC RIGHT.
    public static let blockSyncNote = 9
    public static let blockSecondSyncNote = 10
    public static let blockParams = 16
    public static let paramStride = 20
    public static let paramCount = 12

    /// Model-type value of an empty amp/cab block.
    public static let emptyAmpOrCab: UInt32 = 0x0007_FFFF
    /// Model-type value of an empty FX block.
    public static let emptyFX: UInt32 = 0x020D_FFFF
}

/// Where a block sits in the preset.
public enum BlockSlot: Equatable, Hashable, Sendable, CustomStringConvertible {
    case ampA, ampB, cabA, cabB
    case fx(Int) // 1…8

    /// Order of the 12 blocks inside the preset body.
    public static let bodyOrder: [BlockSlot] = [.ampA, .ampB, .cabA, .cabB] + (1...8).map { .fx($0) }

    /// Item number used in live-edit messages (0x11, 0x13, 0x2D…): note it differs from body order.
    public var wireItem: UInt32 {
        switch self {
        case .ampA: return 0
        case .cabA: return 1
        case .ampB: return 2
        case .cabB: return 3
        case .fx(let n): return UInt32(3 + n)
        }
    }

    public init?(wireItem: UInt32) {
        switch wireItem {
        case 0: self = .ampA
        case 1: self = .cabA
        case 2: self = .ampB
        case 3: self = .cabB
        case 4...11: self = .fx(Int(wireItem) - 3)
        default: return nil
        }
    }

    public var description: String {
        switch self {
        case .ampA: return "Amp A"
        case .ampB: return "Amp B"
        case .cabA: return "Cab A"
        case .cabB: return "Cab B"
        case .fx(let n): return "FX \(n)"
        }
    }
}

/// Signal-path position of a block.
public enum Lane: UInt8, Sendable, CustomStringConvertible {
    case preSplit = 0     // shared path before the amps
    case pathAPre = 1
    case pathBPre = 2
    case pathAPost = 3    // after the cab on path A
    case pathBPost = 4
    case postMixer = 5
    // Observed on an HD500X (not in the published docs): amp and cab blocks use 7 and 8.
    case pathAAmp = 7
    case pathBAmp = 8

    public var description: String {
        switch self {
        case .preSplit: return "pre (shared)"
        case .pathAPre: return "path A pre"
        case .pathBPre: return "path B pre"
        case .pathAPost: return "path A post"
        case .pathBPost: return "path B post"
        case .postMixer: return "post mixer"
        case .pathAAmp: return "path A"
        case .pathBAmp: return "path B"
        }
    }
}

public struct Parameter: Equatable, Sendable {
    public let id: UInt32
    /// The stored 32-bit value. Most parameters are floats (normalised 0…1 for ids 0x3F1000nn);
    /// ids 0x3F0018nn hold signed integers (seen on FX category 0x209). Use `value` / `intValue`.
    public let rawValue: UInt32
    public let heel: Float
    public let toe: Float
    /// 0 none, 1 EXP 1, 2 EXP 2. 3 also occurs on real presets; its meaning is not known yet.
    public let controller: UInt8

    public init(id: UInt32, rawValue: UInt32, heel: Float, toe: Float, controller: UInt8) {
        self.id = id
        self.rawValue = rawValue
        self.heel = heel
        self.toe = toe
        self.controller = controller
    }

    /// True for parameters whose value is a signed integer rather than a float.
    /// Whole numbers: the harmonizer's KEY, SCALE and SHIFT (`0x3F0018nn`), and TEMPO SYNC's note,
    /// which lives in the block header rather than the parameter list.
    public var isInteger: Bool { id & 0xFFFF_FF00 == 0x3F00_1800 || ParameterID.isSyncNote(id) }
    public var value: Float { Float(bitPattern: rawValue) }
    public var intValue: Int32 { Int32(bitPattern: rawValue) }

    /// Fallback label when the name isn't known: the parameter's slot number.
    public var shortLabel: String {
        if isInteger { return String(format: "I%02X", id & 0xFF) }
        if id & 0xFFFF_FF00 == 0x3F01_0000 { return String(format: "X%02X", id & 0xFF) }
        return String(format: "P%02X", id & 0xFF)
    }
}

public struct Block: Equatable, Sendable {
    public let slot: BlockSlot
    public let modelType: UInt32
    public let position: UInt16
    public let laneRaw: UInt8
    public let isActive: Bool
    public let holdsModel: Bool
    /// 0 none, 1…8 FS1…FS8, 9 EXP toe switch.
    public let footswitch: UInt8
    public let parameters: [Parameter]
    /// TEMPO SYNC's note value (see `Units.syncNote`). The pedal keeps it when the model changes,
    /// so it only means something for models with TEMPO SYNC.
    public var syncNote: UInt8 = 0
    public var secondSyncNote: UInt8 = 0

    public var lane: Lane? { Lane(rawValue: laneRaw) }
    public var isEmpty: Bool {
        modelType == PresetLayout.emptyAmpOrCab || modelType == PresetLayout.emptyFX
    }
}

public enum PresetError: Error, Equatable, CustomStringConvertible {
    case wrongSize(Int)
    public var description: String {
        switch self {
        case .wrongSize(let n): return "preset body is \(n) bytes, expected \(PresetLayout.size)"
        }
    }
}

/// A decoded preset body. `bytes` is kept verbatim so nothing is lost when writing it back.
public struct PresetBody: Equatable, Sendable {
    public internal(set) var bytes: [UInt8]

    public init(bytes: [UInt8]) throws {
        guard bytes.count == PresetLayout.size else { throw PresetError.wrongSize(bytes.count) }
        self.bytes = bytes
    }

    public var name: String {
        let raw = bytes[PresetLayout.name..<(PresetLayout.name + PresetLayout.nameLength)]
        let chars = raw.prefix { $0 != 0 }.map { (0x20...0x7E).contains($0) ? Character(UnicodeScalar($0)) : "?" }
        return String(chars).trimmingCharacters(in: .whitespaces)
    }

    public var tempo: Float { bytes.f32LE(at: PresetLayout.tempo) }

    /// Sets the tempo (BPM), as the pedal stores it.
    public mutating func setTempo(_ bpm: Float) {
        let bits = Tempo.clamped(bpm).bitPattern
        for i in 0..<4 { bytes[PresetLayout.tempo + i] = UInt8(truncatingIfNeeded: bits >> (8 * UInt32(i))) }
    }
    public var input1Source: UInt8 { bytes[PresetLayout.input1Source] }
    public var input2Source: UInt8 { bytes[PresetLayout.input2Source] }

    public var blocks: [Block] {
        BlockSlot.bodyOrder.enumerated().map { index, slot in
            let base = PresetLayout.blocks + index * PresetLayout.blockStride
            let params = (0..<PresetLayout.paramCount).compactMap { p -> Parameter? in
                let o = base + PresetLayout.blockParams + p * PresetLayout.paramStride
                let id = bytes.u32LE(at: o)
                guard id != 0 else { return nil }
                return Parameter(
                    id: id,
                    rawValue: bytes.u32LE(at: o + 4),
                    heel: bytes.f32LE(at: o + 8),
                    toe: bytes.f32LE(at: o + 12),
                    controller: bytes[o + 16]
                )
            }
            return Block(
                slot: slot,
                modelType: bytes.u32LE(at: base + PresetLayout.blockModelType),
                position: bytes.u16LE(at: base + PresetLayout.blockPosition),
                laneRaw: bytes[base + PresetLayout.blockLane],
                isActive: bytes[base + PresetLayout.blockActive] != 0,
                holdsModel: bytes[base + PresetLayout.blockHoldsModel] != 0,
                footswitch: bytes[base + PresetLayout.blockFootswitch],
                parameters: params,
                syncNote: bytes[base + PresetLayout.blockSyncNote],
                secondSyncNote: bytes[base + PresetLayout.blockSecondSyncNote]
            )
        }
    }
}

extension PresetBody {
    public enum Update: Equatable, Sendable {
        /// The change was written into this copy.
        case applied
        /// The change can't be mirrored byte-for-byte (e.g. a new model brings new parameters):
        /// read the edit buffer again.
        case needsReload
        /// The event doesn't concern the preset's blocks.
        case notApplicable
    }

    /// Byte offset of a block inside the body.
    public static func offset(of slot: BlockSlot) -> Int {
        PresetLayout.blocks + BlockSlot.bodyOrder.firstIndex(of: slot)! * PresetLayout.blockStride
    }

    /// Mirrors a change the pedal pushed into this copy of the edit buffer.
    public mutating func apply(_ event: PODEvent) -> Update {
        switch event {
        case let .parameterChanged(field, slot?, _, id, value):
            if ParameterID.isSyncNote(id) {
                return field == .value && setParameter(slot, id: id, rawValue: value.bitPattern) ? .applied : .notApplicable
            }
            let base = Self.offset(of: slot)
            for p in 0..<PresetLayout.paramCount {
                let o = base + PresetLayout.blockParams + p * PresetLayout.paramStride
                guard bytes.u32LE(at: o) == id else { continue }
                let fieldOffset = field == .value ? 4 : (field == .heel ? 8 : 12)
                bytes.setU32LE(value.bitPattern, at: o + fieldOffset)
                return .applied
            }
            return .needsReload
        case let .controllerChanged(slot?, _, id, controller):
            return setController(slot, id: id, controller: controller) ? .applied : .needsReload
        case let .bypassChanged(slot?, _, on):
            bytes[Self.offset(of: slot) + PresetLayout.blockActive] = on ? 1 : 0
            return .applied
        case .modelChanged:
            return .needsReload
        case let .footswitchChanged(slot?, _, footswitch):
            setFootswitch(slot, footswitch)
            return .applied
        case let .presetSettingChanged(id, isFloat, raw):
            // Cab settings are mirrored; the rest (mixer, inputs…) aren't decoded, so read them again.
            return applyPresetSetting(id: id, isFloat: isFloat, raw: raw) == true ? .applied : .needsReload
        default:
            return .notApplicable
        }
    }
}

/// A preset's blocks arranged the way the signal flows: shared pre-FX, then two paths
/// (FX, amp, cab, FX), the mixer, then post-FX. Empty slots are left out.
public struct SignalChain: Equatable, Sendable {
    public let pre: [Block]
    public let pathA: [Block]
    public let pathB: [Block]
    public let post: [Block]
    /// Blocks whose lane value isn't understood yet, so they still get shown.
    public let unplaced: [Block]

    public init(_ body: PresetBody) {
        let blocks = body.blocks
        let fx = blocks.filter { if case .fx = $0.slot { return !$0.isEmpty } else { return false } }
        func lane(_ value: Lane) -> [Block] {
            fx.filter { $0.lane == value }.sorted { $0.position < $1.position }
        }
        func ampAndCab(_ amp: BlockSlot, _ cab: BlockSlot) -> [Block] {
            guard let a = blocks.first(where: { $0.slot == amp }), !a.isEmpty else { return [] }
            return [a] + blocks.filter { $0.slot == cab && !$0.isEmpty }
        }
        pre = lane(.preSplit)
        pathA = lane(.pathAPre) + ampAndCab(.ampA, .cabA) + lane(.pathAPost)
        pathB = lane(.pathBPre) + ampAndCab(.ampB, .cabB) + lane(.pathBPost)
        post = lane(.postMixer)
        let known: Set<UInt8> = [0, 1, 2, 3, 4, 5]
        unplaced = fx.filter { !known.contains($0.laneRaw) }
    }

    /// Two amp paths in use (otherwise path B is empty and can be hidden).
    public var isDualPath: Bool { !pathB.isEmpty }
}

/// A memory location on the pedal: 8 setlists × 64 presets (banks 1–16, A–D).
public struct PresetLocation: Equatable, Hashable, Sendable, CustomStringConvertible {
    public static let setCount = 8
    public static let presetsPerSet = 64

    /// 0-based setlist.
    public let set: Int
    /// 0-based preset index within the setlist.
    public let preset: Int

    public init?(set: Int, preset: Int) {
        guard (0..<Self.setCount).contains(set), (0..<Self.presetsPerSet).contains(preset) else { return nil }
        self.set = set
        self.preset = preset
    }

    /// Parses "SET:PRESET" with a 1-based setlist and either a pedal name ("12B") or a 0-based index ("45").
    public init?(parsing text: String) {
        let parts = text.split(separator: ":")
        guard parts.count == 2, let setNumber = Int(parts[0]) else { return nil }
        let presetText = parts[1].uppercased()
        let preset: Int
        if let index = Int(presetText) {
            preset = index
        } else if let letter = presetText.last, let bankNumber = Int(presetText.dropLast()),
                  let column = "ABCD".firstIndex(of: letter) {
            preset = (bankNumber - 1) * 4 + "ABCD".distance(from: "ABCD".startIndex, to: column)
        } else {
            return nil
        }
        self.init(set: setNumber - 1, preset: preset)
    }

    /// Value used by PresetQuery / PresetSet.
    public var wireValue: UInt32 { UInt32(set) << 16 | UInt32(preset) }

    /// Name as shown on the pedal, e.g. "12B".
    public var bankName: String { "\(preset / 4 + 1)\(["A", "B", "C", "D"][preset % 4])" }

    public var description: String { "setlist \(set + 1), preset \(bankName)" }
}
