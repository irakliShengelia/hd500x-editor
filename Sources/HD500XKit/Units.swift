import Foundation

// Real units for the pedal's 0…1 values, as POD HD500X Edit shows them.
//
// Each FX parameter record in the editor carries a type code (`ParameterInfo.format`). Main
// parameters are knobs: `SetKnobEditPropertiesFromType` gives each type a range, a curve and a
// format (all linear, e.g. type 16 = 20…2000 ms). Secondary parameters are menus:
// `SetMenuPropertiesFromType` gives each type a list of choices at even steps of 0…1 (or whole
// numbers for KEY, SCALE and SHIFT). The numbers live here; the menu words Line 6 translates
// ("Sine", "Square"…) are read from the editor's `MENU` strings at run time.

/// How a parameter reads: a knob in real units, or one of a few choices.
public enum ParameterDisplay: Equatable, Sendable {
    case knob(KnobScale)
    case choices(ChoiceList)

    public var scale: KnobScale? {
        if case .knob(let scale) = self { return scale }
        return nil
    }

    public var choiceList: ChoiceList? {
        if case .choices(let list) = self { return list }
        return nil
    }
}

/// A knob whose 0…1 value maps in a straight line onto `low…high` in `unit`.
public struct KnobScale: Equatable, Sendable {
    public enum Unit: String, Sendable {
        case percent, decibels, hertz, kilohertz, milliseconds, semitones, pan

        /// The symbol written after a number ("" for pan, which writes L/R).
        public var symbol: String {
            switch self {
            case .percent: return "%"
            case .decibels: return "dB"
            case .hertz: return "Hz"
            case .kilohertz: return "kHz"
            case .milliseconds: return "ms"
            case .semitones: return "semitones"
            case .pan: return ""
            }
        }
    }

    public let unit: Unit
    public let low: Double
    public let high: Double
    /// Digits after the point, as Line 6 shows them.
    public let decimals: Int
    /// Delay TIME and modulation SPEED: they follow the song tempo when the block's TEMPO SYNC is on.
    public let followsTempo: Bool

    public init(unit: Unit, low: Double, high: Double, decimals: Int, followsTempo: Bool = false) {
        self.unit = unit
        self.low = low
        self.high = high
        self.decimals = decimals
        self.followsTempo = followsTempo
    }

    /// Plain 0–100 %. The app shows tenths, finer than Line 6's whole percents.
    public static let percent = KnobScale(unit: .percent, low: 0, high: 100, decimals: 1)

    public var isPercent: Bool { unit == .percent && low == 0 && high == 100 }

    /// The value in real units.
    public func display(_ value: Float) -> Double {
        low + Double(min(max(value, 0), 1)) * (high - low)
    }

    /// The 0…1 value for a reading in real units, clamped to the knob's range.
    public func value(forDisplay reading: Double) -> Float {
        Float(min(max((reading - low) / (high - low), 0), 1))
    }

    /// "350 ms", "-3.5 dB", "12.5 kHz", "Center", "40% L", "+7.0 semitones".
    public func text(_ value: Float) -> String {
        text(display: display(value))
    }

    public func text(display reading: Double) -> String {
        switch unit {
        case .pan:
            let amount = Int(reading.rounded())
            if amount == 0 { return "Center" }
            return "\(abs(amount))% \(amount < 0 ? "L" : "R")"
        case .semitones:
            return String(format: "%+.1f semitones", reading)
        case .percent:
            return String(format: "%.\(decimals)f%%", reading)
        default:
            return "\(number(reading)) \(unit.symbol)"
        }
    }

    /// The reading without its unit, as typed into a field ("350", "-3.5", "Center" → "0").
    public func number(_ reading: Double) -> String {
        if decimals == 0 { return String(Int(reading.rounded())) }
        let text = String(format: "%.\(decimals)f", reading)
        return text == "-0.0" ? "0.0" : text
    }

    /// The range in words: "20 to 2000 ms", "-12.0 to 12.0 dB", "100% L to 100% R".
    public var rangeText: String {
        switch unit {
        case .pan: return "100% L to 100% R"
        case .semitones: return "\(number(low)) to +\(number(high)) semitones"
        case .percent: return "0 to 100%"
        default: return "\(number(low)) to \(number(high)) \(unit.symbol)"
        }
    }

    /// Reads "350 ms", "-3 dB", "2.5 kHz", "1200 Hz" (for a kHz knob), "40% L", "center", "+7".
    /// Nil if it isn't a reading in this knob's unit.
    public func parse(_ text: String) -> Double? {
        var s = text.trimmingCharacters(in: .whitespaces).lowercased()
        if unit == .pan {
            if ["c", "center", "centre", "middle"].contains(s) { return 0 }
            var sign = 1.0
            if s.hasSuffix("l") || s.hasPrefix("l") { sign = -1 } else if !(s.hasSuffix("r") || s.hasPrefix("r")) { sign = 0 }
            s = s.filter { "0123456789.-+".contains($0) }
            guard let n = Double(s) else { return nil }
            return sign == 0 ? n : sign * abs(n)
        }
        let suffixes: [(String, Double)] = {
            switch unit {
            case .decibels: return [("db", 1)]
            case .hertz: return [("khz", 1000), ("hz", 1)]
            case .kilohertz: return [("khz", 1), ("hz", 0.001)]
            case .milliseconds: return [("ms", 1), ("seconds", 1000), ("second", 1000), ("sec", 1000), ("s", 1000)]
            case .semitones: return [("semitones", 1), ("semitone", 1), ("st", 1)]
            case .percent: return [("%", 1)]
            case .pan: return []
            }
        }()
        var factor = 1.0
        for (suffix, f) in suffixes where s.hasSuffix(suffix) {
            s = String(s.dropLast(suffix.count)).trimmingCharacters(in: .whitespaces)
            factor = f
            break
        }
        guard let n = Double(s) else { return nil }
        // A bare number on a kHz knob is taken as Hz when it can only be Hz (e.g. 12000).
        if unit == .kilohertz, factor == 1, n > high { return n / 1000 }
        return n * factor
    }
}

/// A parameter set from a short list: LFO shapes, on/off switches, step counts, KEY, SCALE…
public struct ChoiceList: Equatable, Sendable {
    public struct Choice: Equatable, Sendable {
        public let label: String
        /// The value stored for this choice: a float for most lists, a whole number for KEY/SCALE/SHIFT.
        public let value: Float
    }

    public let choices: [Choice]
    /// Stored as whole numbers (the harmonizer's KEY, SCALE, SHIFT) rather than 0…1 floats.
    public let isInteger: Bool

    /// The choice a stored value stands for: the nearest one, as the editor rounds.
    public func index(of parameter: Parameter) -> Int? {
        guard !choices.isEmpty else { return nil }
        let value = isInteger ? Float(parameter.intValue) : parameter.value
        guard value.isFinite else { return nil }
        return choices.indices.min { abs(choices[$0].value - value) < abs(choices[$1].value - value) }
    }

    public func label(of parameter: Parameter) -> String? {
        index(of: parameter).map { choices[$0].label }
    }

    /// The choice named `text` (any case), or the only one that contains it.
    public func choice(named text: String) -> Choice? {
        let wanted = text.trimmingCharacters(in: .whitespaces).lowercased()
        if let exact = choices.first(where: { $0.label.lowercased() == wanted }) { return exact }
        let partial = choices.filter { $0.label.lowercased().contains(wanted) }
        return partial.count == 1 ? partial[0] : nil
    }
}

public enum Units {
    /// The knob for a main parameter's type code (`SetKnobEditPropertiesFromType`). Types the
    /// editor doesn't give units (and any it doesn't know) read as 0–100 %.
    public static func knob(type: UInt32) -> KnobScale {
        switch type {
        case 5: return KnobScale(unit: .decibels, low: -12, high: 12, decimals: 1)
        case 6: return KnobScale(unit: .decibels, low: -11, high: 11, decimals: 1)
        case 7: return KnobScale(unit: .decibels, low: -18, high: 18, decimals: 1)
        case 8: return KnobScale(unit: .decibels, low: -96, high: 0, decimals: 1)
        case 9: return KnobScale(unit: .decibels, low: -80, high: 0, decimals: 0)
        case 10: return KnobScale(unit: .decibels, low: 0, high: 24, decimals: 0)
        case 11: return KnobScale(unit: .hertz, low: 75, high: 1400, decimals: 0)
        case 13, 14: return KnobScale(unit: .hertz, low: 0.1, high: 15, decimals: 1, followsTempo: true)
        case 15: return KnobScale(unit: .hertz, low: 0, high: 3520, decimals: 0)
        case 16: return KnobScale(unit: .milliseconds, low: 20, high: 2000, decimals: 0, followsTempo: true)
        case 17: return KnobScale(unit: .milliseconds, low: 0, high: 200, decimals: 0)
        case 18: return KnobScale(unit: .milliseconds, low: 0, high: 800, decimals: 0)
        case 19: return KnobScale(unit: .milliseconds, low: 0, high: 4000, decimals: 0)
        case 20: return KnobScale(unit: .semitones, low: -24, high: 24, decimals: 1)
        case 22: return KnobScale(unit: .pan, low: -100, high: 100, decimals: 0)
        case 26: return KnobScale(unit: .hertz, low: 20, high: 500, decimals: 0)
        case 27: return KnobScale(unit: .kilohertz, low: 5, high: 20, decimals: 1)
        default: return .percent
        }
    }

    /// A menu item: a fixed label, or one of Line 6's translated words (a `MENU` string code).
    enum Item {
        case text(String)
        case word(String)
    }

    /// The choices for a secondary parameter's type code (`SetMenuPropertiesFromType`): items with
    /// their step numbers, and the value of step `last` (steps are evenly spaced from 0).
    static func menu(type: UInt32) -> (items: [(Item, Int)], last: Int, top: Float, isInteger: Bool)? {
        func words(_ codes: [String], top: Float = 1) -> (items: [(Item, Int)], last: Int, top: Float, isInteger: Bool) {
            (codes.enumerated().map { (.word($0.element), $0.offset) }, codes.count - 1, top, false)
        }
        func texts(_ labels: [String], top: Float = 1) -> (items: [(Item, Int)], last: Int, top: Float, isInteger: Bool) {
            (labels.enumerated().map { (.text($0.element), $0.offset) }, labels.count - 1, top, false)
        }
        switch type {
        case 1: // KEY
            return (["A", "A#", "B", "C", "C#", "D", "D#", "E", "F", "F#", "G", "G#"].enumerated().map { (.text($0.element), $0.offset) },
                    11, 11, true)
        case 2: // SCALE
            return (["Smaj", "Smin", "Spmj", "Spmn", "Shmn", "Smmn", "Swhl", "Swdm"].enumerated().map { (.word($0.element), $0.offset) },
                    7, 7, true)
        case 3: // SHIFT: scale steps -8…8, shown as the interval they make
            return ((-8...8).map { (.text(shiftLabel($0)), $0) }, 8, 8, true)
        case 4: // TEMPO SYNC: off, or a note value 2–20
            return ([(.word("OFF_"), 0)] + syncNotes.enumerated().map { (.text($0.element), $0.offset + 2) }, 20, 20, true)
        case 5: return words(["vrST", "vrCR", "vrHZ"])
        case 6: return words(["wvSQ", "wvPW", "wvRM"])
        case 7, 19: return texts((1...8).map(String.init), top: 0.875)
        case 8: return words(["UP__", "DOWN"])
        case 9: return texts(["LP", "BP", "HP"])
        case 10: return words(["LOW_", "HIGH"])
        case 11: return texts(["A", "E", "I", "O", "U"])
        case 12: return words(["UP__", "UPDW"])
        case 13: return texts(["1", "2", "3", "4"])
        case 14: return words(["UP__", "DOWN", "STRO"])
        case 15: return words(["OFF_", "ON__"])
        case 16: return texts(["4", "8", "12", "16"])
        case 17: return words(["CHRS", "VIBR"])
        case 18: return words(["RMPU", "RMPD", "TRGL", "SQRE"])
        case 20: return words(["SINE", "SQRE"])
        case 21: return words(["TRGL", "SINE", "SQRE"])
        case 22: return words(["LEFT", "CNTR", "RIHT"])
        case 23: // pattern steps: Mute, 1…16, Full, Skip
            return ([(.word("MUTE"), 0)] + (1...16).map { (.text(String($0)), $0) } + [(.word("FULL"), 17), (.word("SKIP"), 18)],
                    18, 1, false)
        case 24: return words(["12OF", "HD1O", "12ON", "HD2O"])
        case 25: return words(["34OF", "HD3O", "34ON", "HD4O"])
        case 26: return words(["SLOW", "FAST"])
        case 27: return words(["EVEN", "ODD_"])
        case 28: return ([(.text("0°"), 0), (.text("180°"), 180)], 180, 1, false)
        case 29: return texts(["75 Hz", "150 Hz", "180 Hz", "240 Hz", "500 Hz", "700 Hz", "1000 Hz", "1400 Hz"], top: 0.875)
        case 30: return texts(["200 Hz", "300 Hz", "400 Hz", "800 Hz", "1500 Hz", "3000 Hz", "5000 Hz", "8000 Hz"], top: 0.875)
        default: return nil
        }
    }

    /// SHIFT -8…8: "None" for 0, otherwise the interval ("3rd", "-5th").
    static func shiftLabel(_ step: Int) -> String {
        guard step != 0 else { return "None" }
        let n = abs(step) + 1
        let suffix = n == 2 ? "nd" : n == 3 ? "rd" : "th"
        return "\(step < 0 ? "-" : "")\(n)\(suffix)"
    }

    /// Builds a choice list, looking Line 6's words up in `words` (its `MENU` strings).
    static func choiceList(type: UInt32, words: [String: String]) -> ChoiceList? {
        guard let menu = menu(type: type) else { return nil }
        let choices = menu.items.map { item, step -> ChoiceList.Choice in
            let label: String
            switch item {
            case .text(let text): label = text
            case .word(let code): label = words[code] ?? code.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
            }
            let value = menu.isInteger ? Float(step) : menu.top * Float(step) / Float(menu.last)
            return ChoiceList.Choice(label: label, value: value)
        }
        return ChoiceList(choices: choices, isInteger: menu.isInteger)
    }

    // MARK: Tempo sync

    /// TEMPO SYNC's note values (block byte 9; Stereo Delay's SYNC RIGHT is byte 10). 0 is off.
    /// POD HD500X Edit reads 1 and anything above 20 as a quarter note.
    public static func syncNote(_ raw: UInt8) -> String? {
        guard raw != 0 else { return nil }
        return syncNotes[Int(normalizedSyncNote(raw)) - 2]
    }

    /// The note number POD HD500X Edit uses for a stored byte: 1 and anything above 20 are a quarter note.
    public static func normalizedSyncNote(_ raw: UInt8) -> UInt8 {
        raw == 1 || raw > 20 ? 7 : raw
    }

    static let syncNotes = ["Whole", "Dotted 1/2", "1/2", "1/2 triplet", "Dotted 1/4", "1/4", "1/4 triplet",
                            "Dotted 1/8", "1/8", "1/8 triplet", "Dotted 1/16", "1/16", "1/16 triplet",
                            "Dotted 1/32", "1/32", "1/32 triplet", "Dotted 1/64", "1/64", "1/64 triplet"]
}
