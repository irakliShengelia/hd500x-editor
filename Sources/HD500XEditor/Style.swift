import HD500XKit
import SwiftUI

extension Block {
    var isAmp: Bool { slot == .ampA || slot == .ampB }
    var isCab: Bool { slot == .cabA || slot == .cabB }
    var fxCategory: FXCategory? { FXCategory(modelType: modelType) }

    /// The pedal's "no cab" choice: a cab slot whose model number is FFFF.
    var isNoCab: Bool { isCab && modelType & 0xFFFF == 0xFFFF }

    /// "Amp", "Cab", or the FX category ("Delay", "Reverb", …).
    var kindLabel: String {
        if isAmp { return "Amp" }
        if isCab { return "Cab" }
        return fxCategory?.name ?? "FX"
    }

    /// Line 6's model name, or the model number when names aren't available.
    func modelName(_ catalog: ModelCatalog) -> String {
        if let name = catalog.name(ofModel: modelType) { return name }
        return isNoCab ? "No Cab" : String(format: "Model %04X", modelType & 0xFFFF)
    }

    /// Parameters in the order the pedal shows them, with names where known.
    func namedParameters(_ catalog: ModelCatalog) -> [(parameter: Parameter, name: String?)] {
        let infos = catalog.parameters(ofModel: modelType)
        let rank = Dictionary(infos.enumerated().map { ($0.element.id, $0.offset) }, uniquingKeysWith: { a, _ in a })
        return catalog.allParameters(of: self).enumerated()
            .sorted { (rank[$0.element.id] ?? 100 + $0.offset) < (rank[$1.element.id] ?? 100 + $1.offset) }
            .map { item in (item.element, infos.first { $0.id == item.element.id }?.name) }
    }

    /// Stand-in when there's no picture of the model.
    var symbolName: String {
        if isNoCab { return "speaker.slash" }
        if isAmp { return "dial.high" }
        if isCab { return "hifispeaker" }
        return "waveform"
    }

    var footswitchLabel: String? {
        switch footswitch {
        case 0: return nil
        case 9: return "TOE"
        default: return "FS\(footswitch)"
        }
    }

    var tint: Color {
        if isAmp { return .orange }
        if isCab { return .brown }
        switch fxCategory {
        case .dynamics?: return .indigo
        case .distortion?: return .red
        case .eq?: return .green
        case .modulation?: return .purple
        case .delay?: return .blue
        case .reverb?: return .teal
        case .filter?: return .mint
        case .pitch?: return .pink
        case .wah?: return .yellow
        case .volumePan?, .fxLoop?, nil: return .gray
        }
    }
}

extension Parameter {
    var controllerLabel: String? {
        switch controller {
        case 0: return nil
        case 1: return "EXP 1"
        case 2: return "EXP 2"
        default: return "CTL \(controller)"
        }
    }

    var valueText: String {
        if isInteger { return "\(intValue)" }
        guard value.isFinite else { return "—" }
        return String(format: "%.1f%%", value * 100)
    }

    /// Same setting, ignoring where an expression pedal has moved a knob it controls.
    func hasSameSetting(as other: Parameter) -> Bool {
        id == other.id && controller == other.controller && heel == other.heel && toe == other.toe
            && (controller != 0 || rawValue == other.rawValue)
    }
}

extension PresetLocation {
    /// "1B" style name with the 1-based setlist, e.g. "Setlist 1 · 1B".
    var shortDescription: String { "Setlist \(set + 1) · \(bankName)" }
}
