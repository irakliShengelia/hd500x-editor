import AppKit
import HD500XKit
import SwiftUI

/// One parameter in the inspector, with fine control:
/// - the value in real units (ms, Hz, dB, %…), typed in exactly or nudged with − / + (1% of the
///   knob's travel, or 0.1% with Option held);
/// - settings with a few choices (LFO shape, on/off, KEY, SCALE, SHIFT…) picked from a menu;
/// - which expression pedal the knob follows, and where it sits at heel and toe;
/// - "Revert This Knob" back to the saved preset's value.
struct ParameterRow: View {
    @Environment(PedalStore.self) private var store
    let block: Block
    let parameter: Parameter
    let name: String?
    let tint: Color
    let editable: Bool

    private var slot: BlockSlot { block.slot }
    private var label: String { name ?? parameter.shortLabel }
    private var display: ParameterDisplay? { store.catalog.display(of: parameter.id, model: block.modelType) }
    private var choices: ChoiceList? { display?.choiceList }
    private var scale: KnobScale { display?.scale ?? .percent }
    private var isKnob: Bool { !parameter.isInteger && choices == nil && parameter.value.isFinite }
    private var followsPedal: Bool { parameter.controller != 0 }
    private var saved: Parameter? { store.savedParameter(slot, id: parameter.id, model: block.modelType) }
    /// The note a TIME or SPEED knob follows while TEMPO SYNC is on.
    private var syncedNote: String? { store.catalog.syncedNote(of: parameter.id, in: block) }

    private func text(_ p: Parameter) -> String { store.catalog.valueText(of: p, model: block.modelType) }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(label)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .help(String(format: "Parameter ID 0x%08X", parameter.id))
                if isKnob { PedalAssignment(slot: slot, parameter: parameter, scale: scale, editable: editable) }
                Spacer(minLength: 4)
                trailing
            }
            if isKnob {
                if let syncedNote {
                    Label("Synced to tempo: \(syncedNote)", systemImage: "metronome")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .help("TEMPO SYNC is on, so the pedal plays a \(syncedNote) note at the preset's tempo. "
                              + "The time set here is used when TEMPO SYNC is off.")
                }
                if followsPedal {
                    ValueBar(value: Double(parameter.value), tint: tint,
                             heel: Double(parameter.heel), toe: Double(parameter.toe))
                        .help("Follows \(parameter.controllerLabel ?? "the pedal"): it moves between heel and toe")
                    let pedalEditable = editable && parameter.controller <= 2
                    PedalEnd(title: "Heel", slot: slot, parameter: parameter, field: .heel, scale: scale, tint: tint, editable: pedalEditable)
                    PedalEnd(title: "Toe", slot: slot, parameter: parameter, field: .toe, scale: scale, tint: tint, editable: pedalEditable)
                } else if editable {
                    Slider(value: Binding(
                        get: { Double(parameter.value) },
                        set: { store.setParameter(slot, id: parameter.id, value: Float($0)) }
                    ), in: 0...1) {
                        Text(label)
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .tint(tint)
                } else {
                    ValueBar(value: Double(parameter.value), tint: tint)
                }
            }
        }
        .contextMenu { menu }
    }

    @ViewBuilder private var trailing: some View {
        if let choices {
            ChoiceControl(slot: slot, parameter: parameter, label: label, list: choices, editable: editable)
        } else if parameter.isInteger {
            IntegerControl(slot: slot, parameter: parameter, editable: editable)
        } else if isKnob, !followsPedal, editable {
            FineValue(value: parameter.value, scale: scale, label: label) { store.setParameter(slot, id: parameter.id, value: $0) }
        } else {
            Text(text(parameter))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
        }
    }

    @ViewBuilder private var menu: some View {
        if editable, let saved, !saved.hasSameSetting(as: parameter) {
            Button("Revert This Knob to \(text(saved))") { store.revertParameter(slot, to: saved, from: parameter) }
        }
        if editable, isKnob, parameter.controller <= 2 {
            Menu("Follow") {
                ForEach(PedalAssignment.choices, id: \.controller) { choice in
                    Button(choice.title) { store.setController(slot, id: parameter.id, controller: choice.controller) }
                        .disabled(choice.controller == parameter.controller)
                }
            }
        }
        Button("Copy Value") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text(parameter), forType: .string)
        }
    }
}

// MARK: - Fine value

/// The value in real units as a number you can type over, with − and + either side. − and + move
/// the knob 1% of its travel; with Option held, 0.1%.
struct FineValue: View {
    let value: Float
    var scale: KnobScale = .percent
    let label: String
    let set: (Float) -> Void
    @State private var text = ""
    /// What the field last showed by itself: leaving it unchanged sends nothing.
    @State private var shown = ""
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 2) {
            step(-1)
            HStack(spacing: unitLabel == "%" ? 1 : 3) {
                TextField(label, text: $text)
                    .labelsHidden()
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .font(.callout.monospacedDigit())
                    .frame(width: fieldWidth)
                    .focused($focused)
                    .onSubmit(commit)
                    .accessibilityLabel(scale.unit == .pan ? label : "\(label), \(scale.unit.rawValue)")
                if !unitLabel.isEmpty {
                    Text(unitLabel).font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 1)
            .background(RoundedRectangle(cornerRadius: 4).fill(focused ? Color(nsColor: .textBackgroundColor) : .clear))
            .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(focused ? Color.accentColor : .clear))
            step(1)
        }
        .onAppear { show(value) }
        .onChange(of: value) {
            // Follow changes from the pedal or an agent unless the player has started typing.
            if !focused || text == shown { show(value) }
        }
        .onChange(of: scale) { show(value) }
        .onChange(of: focused) { if !focused { commit() } }
        .help("\(scale.rangeText). Type an exact value, or use − and +. Hold Option for finer steps.")
    }

    /// Short unit after the number; pan writes L/R in the number itself.
    private var unitLabel: String {
        switch scale.unit {
        case .pan: return ""
        case .semitones: return "st"
        default: return scale.unit.symbol
        }
    }

    /// Wide enough for the longest reading this knob can show.
    private var fieldWidth: CGFloat {
        let longest = [scale.low, scale.high, (scale.low + scale.high) / 2]
            .map { format(scale.value(forDisplay: $0)).count }.max() ?? 4
        return CGFloat(max(4, longest)) * 7.5 + 4
    }

    private func step(_ direction: Float) -> some View {
        Button {
            let size: Float = NSEvent.modifierFlags.contains(.option) ? 0.001 : 0.01
            let next = ((value + direction * size) / size).rounded() * size
            set(min(1, max(0, next)))
        } label: {
            Label(direction < 0 ? "Decrease \(label)" : "Increase \(label)",
                  systemImage: direction < 0 ? "minus" : "plus")
                .labelStyle(.iconOnly)
                .font(.caption2.weight(.semibold))
                .frame(width: 14, height: 14)
                .contentShape(Rectangle())
        }
        .buttonStyle(.borderless)
        .buttonRepeatBehavior(.enabled)
        .disabled(direction < 0 ? value <= 0 : value >= 1)
    }

    private func show(_ value: Float) {
        text = format(value)
        shown = text
    }

    private func commit() {
        // Only what was typed: the shown text is rounded, so sending it back would nudge the knob.
        guard text != shown else { return }
        let typed = text.replacingOccurrences(of: ",", with: ".")
        if let reading = scale.parse(typed), reading.isFinite {
            let next = scale.value(forDisplay: reading)
            if abs(next - value) > 0.00001 { set(next) }
            show(next)
        } else {
            show(value)
        }
    }

    private func format(_ value: Float) -> String {
        let reading = scale.display(value)
        switch scale.unit {
        case .pan: return scale.text(display: reading).replacingOccurrences(of: "% ", with: "")
        case .semitones: return String(format: "%+.1f", reading)
        default: return scale.number(reading)
        }
    }
}

// MARK: - Choices

/// A setting with a few choices (LFO shape, on/off, step count, KEY, SCALE, SHIFT…), as a menu.
private struct ChoiceControl: View {
    @Environment(PedalStore.self) private var store
    let slot: BlockSlot
    let parameter: Parameter
    let label: String
    let list: ChoiceList
    let editable: Bool

    var body: some View {
        let current = list.index(of: parameter)
        if editable {
            Picker(label, selection: Binding(
                get: { current ?? -1 },
                set: { index in
                    guard list.choices.indices.contains(index), index != current else { return }
                    let value = list.choices[index].value
                    if list.isInteger {
                        store.setInteger(slot, id: parameter.id, value: Int32(value))
                    } else {
                        store.setParameter(slot, id: parameter.id, value: value)
                    }
                }
            )) {
                ForEach(list.choices.indices, id: \.self) { index in
                    Text(list.choices[index].label).tag(index)
                }
            }
            .labelsHidden()
            .controlSize(.small)
            .fixedSize()
        } else {
            Text(current.map { list.choices[$0].label } ?? "\(parameter.intValue)")
                .font(.callout)
                .foregroundStyle(.secondary)
        }
    }
}

// MARK: - Expression pedal

/// Which pedal a knob follows: a small menu, highlighted when a pedal is assigned.
private struct PedalAssignment: View {
    @Environment(PedalStore.self) private var store
    let slot: BlockSlot
    let parameter: Parameter
    let scale: KnobScale
    let editable: Bool

    static let choices: [(controller: UInt8, title: String)] = [(0, "No Pedal"), (1, "EXP 1"), (2, "EXP 2")]

    var body: some View {
        let assigned = parameter.controller != 0
        let badge = Text(parameter.controllerLabel ?? "EXP")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(assigned ? Color.primary : Color.secondary)
            .padding(.horizontal, 5)
            .padding(.vertical, 1)
            .background(Capsule().fill(assigned ? Color.blue.opacity(0.22) : Color.secondary.opacity(0.1)))
        if editable, parameter.controller <= 2 {
            Menu {
                ForEach(Self.choices, id: \.controller) { choice in
                    Button {
                        store.setController(slot, id: parameter.id, controller: choice.controller)
                    } label: {
                        if choice.controller == parameter.controller {
                            Label(choice.title, systemImage: "checkmark")
                        } else {
                            Text(choice.title)
                        }
                    }
                }
            } label: { badge }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .accessibilityLabel("Expression pedal")
            .accessibilityValue(parameter.controllerLabel ?? "None")
            .help(assigned ? "Follows \(parameter.controllerLabel!). Choose another pedal or none."
                           : "Make this knob follow an expression pedal")
        } else if assigned {
            badge.help("Controlled by \(parameter.controllerLabel ?? "a controller"): heel \(scale.text(parameter.heel)), toe \(scale.text(parameter.toe))")
        }
    }
}

/// Where the knob sits with the pedal at heel or toe.
private struct PedalEnd: View {
    @Environment(PedalStore.self) private var store
    let title: String
    let slot: BlockSlot
    let parameter: Parameter
    let field: PODEvent.ParameterField
    let scale: KnobScale
    let tint: Color
    let editable: Bool

    private var value: Float { field == .heel ? parameter.heel : parameter.toe }

    var body: some View {
        HStack(spacing: 6) {
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
                .frame(width: 28, alignment: .leading)
            if editable {
                Slider(value: Binding(
                    get: { Double(value) },
                    set: { store.setPedalPosition(slot, id: parameter.id, field: field, value: Float($0)) }
                ), in: 0...1) {
                    Text("\(title) position")
                }
                .labelsHidden()
                .controlSize(.mini)
                .tint(tint)
                FineValue(value: value, scale: scale, label: title) {
                    store.setPedalPosition(slot, id: parameter.id, field: field, value: $0)
                }
            } else {
                ValueBar(value: Double(value), tint: tint)
                Text(scale.text(value))
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
    }
}

// MARK: - Whole numbers

/// Whole-number settings. The harmonizer's SCALE uses the names in Line 6's menu; other numbers
/// are shown as numbers.
private struct IntegerControl: View {
    @Environment(PedalStore.self) private var store
    let slot: BlockSlot
    let parameter: Parameter
    let editable: Bool

    /// The harmonizer (0x0209_0003): KEY 0x3F001801 (12 keys), SCALE 0x3F001803 (8 scales),
    /// SHIFT 0x3F001802 (−8…8 scale steps). With POD HD500X Edit installed these are menus instead.
    private var range: ClosedRange<Int32>? { ParameterID.integerRange(parameter.id) }

    static let scales = ["Major", "Minor", "Maj Pent", "Min Pent", "HarmMin", "Mel Min", "Whole", "Whole D"]

    private var text: String {
        let v = parameter.intValue
        if parameter.id == 0x3F00_1803, Self.scales.indices.contains(Int(v)) { return Self.scales[Int(v)] }
        return "\(v)"
    }

    var body: some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
            if editable, let range {
                Stepper(text, value: Binding(
                    get: { parameter.intValue },
                    set: { store.setInteger(slot, id: parameter.id, value: min(range.upperBound, max(range.lowerBound, $0))) }
                ), in: range)
                .labelsHidden()
                .controlSize(.small)
            }
        }
    }
}

// MARK: - Bar

struct ValueBar: View {
    let value: Double
    let tint: Color
    var heel: Double?
    var toe: Double?

    var body: some View {
        GeometryReader { geo in
            let width = geo.size.width
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule()
                    .fill(tint.gradient)
                    .frame(width: max(4, width * min(max(value, 0), 1)))
                    .animation(.easeOut(duration: 0.12), value: value)
                if let heel, let toe {
                    Rectangle().fill(.blue).frame(width: 2, height: 10).offset(x: width * min(max(heel, 0), 1) - 1)
                    Rectangle().fill(.blue).frame(width: 2, height: 10).offset(x: width * min(max(toe, 0), 1) - 1)
                }
            }
        }
        .frame(height: 6)
    }
}

// MARK: - Cab

/// A cab's mic and tone settings. The pedal keeps one set per path; they change with the cab
/// model's defaults when the cab changes.
struct CabSettingsView: View {
    @Environment(PedalStore.self) private var store
    let block: Block
    let preset: PresetBody
    let editable: Bool

    private var tint: Color { block.tint }

    var body: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 24, alignment: .top)],
                  alignment: .leading, spacing: 14) {
            MicChoice(block: block, mic: Int(preset.cabSetting(.mic, block.slot) ?? 0), editable: editable)
            ForEach(CabSetting.allCases.filter { !$0.isMic }, id: \.self) { setting in
                if let value = preset.cabSetting(setting, block.slot) {
                    CabSettingRow(block: block, setting: setting, value: value, tint: tint, editable: editable)
                }
            }
        }
    }
}

private struct MicChoice: View {
    @Environment(PedalStore.self) private var store
    let block: Block
    let mic: Int
    let editable: Bool

    var body: some View {
        let name = store.catalog.name(of: .mic)
        let saved = store.savedCabSetting(block.slot, .mic, model: block.modelType)
        HStack(spacing: 10) {
            MicPicture(index: mic)
                .frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.callout.weight(.medium))
                if editable {
                    Picker(name, selection: Binding(
                        get: { mic },
                        set: { store.setCabSetting(block.slot, .mic, value: Float($0)) }
                    )) {
                        ForEach(0..<CabSetting.micCount, id: \.self) { index in
                            Text(store.catalog.micName(index)).tag(index)
                        }
                    }
                    .labelsHidden()
                    .controlSize(.small)
                    .fixedSize()
                } else {
                    Text(store.catalog.micName(mic)).font(.callout).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .contextMenu {
            if editable, let saved, Int(saved) != mic {
                Button("Revert to \(store.catalog.micName(Int(saved)))") {
                    store.setCabSetting(block.slot, .mic, value: saved)
                }
            }
        }
    }
}

private struct CabSettingRow: View {
    @Environment(PedalStore.self) private var store
    let block: Block
    let setting: CabSetting
    let value: Float
    let tint: Color
    let editable: Bool

    var body: some View {
        let name = store.catalog.name(of: setting)
        let saved = store.savedCabSetting(block.slot, setting, model: block.modelType)
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Text(name)
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .help(String(format: "Preset setting 0x%02X", setting.settingID(block.slot) ?? 0))
                Spacer(minLength: 4)
                if editable {
                    FineValue(value: value, scale: setting.scale, label: name) { store.setCabSetting(block.slot, setting, value: $0) }
                } else {
                    Text(setting.scale.text(value))
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
            }
            if editable {
                Slider(value: Binding(
                    get: { Double(value) },
                    set: { store.setCabSetting(block.slot, setting, value: Float($0)) }
                ), in: 0...1) {
                    Text(name)
                }
                .labelsHidden()
                .controlSize(.small)
                .tint(tint)
            } else {
                ValueBar(value: Double(value), tint: tint)
            }
        }
        .contextMenu {
            if editable, let saved, saved != value {
                Button("Revert This Setting to \(setting.scale.text(saved))") {
                    store.setCabSetting(block.slot, setting, value: saved)
                }
            }
            Button("Copy Value") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(setting.scale.text(value), forType: .string)
            }
        }
    }
}
