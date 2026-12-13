import HD500XKit
import SwiftUI

struct DetailView: View {
    @Environment(PedalStore.self) private var store
    @AppStorage("showsFootswitches") private var showsFootswitches = true

    var body: some View {
        VStack(spacing: 0) {
            if let preset = store.displayedPreset {
                PresetHeader(preset: preset)
                Divider()
                ChainCanvas(chain: SignalChain(preset))
                    .background(.background.secondary)
                if store.isShowingLive && showsFootswitches {
                    Divider()
                    FootswitchPanel()
                }
                Divider()
                InspectorView(preset: preset)
            } else {
                placeholder
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            StatusBar()
        }
    }

    @ViewBuilder private var placeholder: some View {
        switch store.connection {
        case .connecting:
            ProgressView("Connecting to the pedal…")
        case .waitingForPedal:
            ContentUnavailableView {
                Label("Connect your POD HD500X", systemImage: "cable.connector")
            } description: {
                Text("Plug the pedal into this Mac with a USB cable and switch it on. The editor connects by itself. No Line 6 driver is needed.")
            }
        case .busy:
            ContentUnavailableView {
                Label("The pedal is in use", systemImage: "lock")
            } description: {
                Text("Another program has the POD open. Quit POD HD500X Edit (or hd500x-probe) and the editor connects by itself.")
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("Couldn't connect", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { store.connect() }
            }
        case .connected:
            if case .stored(let location)? = store.selection {
                ProgressView("Reading \(location.bankName) from the pedal…")
            } else {
                ProgressView()
            }
        }
    }
}

// MARK: - Header

private struct PresetHeader: View {
    @Environment(PedalStore.self) private var store
    let preset: PresetBody

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(preset.name.isEmpty ? "Untitled" : preset.name)
                        .font(.system(size: 28, weight: .semibold))
                        .textSelection(.enabled)
                    if store.isShowingLive {
                        Button {
                            store.isRenaming = true
                        } label: {
                            Image(systemName: "pencil")
                        }
                        .buttonStyle(.borderless)
                        .help("Rename")
                        .accessibilityLabel("Rename")
                        .disabled(!store.canEdit)
                    }
                }
                Text(subtitle)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if store.isWriting {
                ProgressView().controlSize(.small)
            }
            if store.isShowingLive {
                if store.hasUnsavedChanges {
                    Label("Edited", systemImage: "pencil.circle.fill")
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.orange)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Capsule().fill(.orange.opacity(0.12)))
                        .help("The sound on the pedal has changes its slot doesn't. Save to keep them.")
                }
                Label("Live from the pedal", systemImage: "dot.radiowaves.left.and.right")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.green)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(.green.opacity(0.12)))
                ControlGroup {
                    Button { store.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                        .disabled(!store.canUndo)
                        .help(store.undoName.map { "Undo \($0) (⌘Z)" } ?? "Nothing to undo")
                    Button { store.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                        .disabled(!store.canRedo)
                        .help(store.redoName.map { "Redo \($0) (⇧⌘Z)" } ?? "Nothing to redo")
                }
                .controlGroupStyle(.navigation)
                .labelStyle(.iconOnly)
                .fixedSize()
                Button("Revert") { store.revert() }
                    .disabled(!store.canEdit || !store.hasUnsavedChanges)
                    .help("Throw away the changes and go back to the saved version (undoable)")
                Button("Save") { store.save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!store.canEdit || store.location == nil)
                    .help("Store this sound in \(store.location?.shortDescription ?? "its slot"), like SAVE on the pedal")
            } else {
                Label("Stored preset", systemImage: "tray.full")
                    .font(.callout.weight(.medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Capsule().fill(.quaternary))
                    .help("Viewing a stored preset doesn't change what the pedal is playing")
                if case .stored(let location)? = store.selection {
                    if location == store.location {
                        Button("Show Live") { store.select(.live) }
                            .help("This is the preset the pedal is playing")
                    } else {
                        Button("Play on Pedal") { store.requestPlay(location) }
                            .buttonStyle(.borderedProminent)
                            .disabled(store.isWriting || !store.connection.isConnected)
                            .help("Switch the pedal to this preset, to hear and edit it")
                    }
                }
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
    }

    private var subtitle: String {
        var parts: [String] = []
        let location: PresetLocation? = {
            if case .stored(let l)? = store.selection { return l }
            return store.location
        }()
        if let location {
            parts.append(store.setlistTitle(location.set))
            parts.append(location.bankName)
        }
        parts.append("\(Tempo.text(preset.tempo)) BPM")
        let used = preset.blocks.filter { !$0.isEmpty && !$0.isCab }.count
        parts.append("\(used) blocks")
        return parts.joined(separator: " · ")
    }
}

// MARK: - Signal chain

/// Shows the whole chain at once. A chain too wide for one row continues after the mixer on a
/// second row; whatever still doesn't fit shrinks (down to 70%) and then scrolls.
private struct ChainCanvas: View {
    let chain: SignalChain
    @State private var oneRow: CGSize = .zero
    @State private var twoRows: CGSize = .zero
    private let margin: CGFloat = 24

    var body: some View {
        GeometryReader { geo in
            let room = CGSize(width: geo.size.width - 2 * margin, height: geo.size.height - 2 * margin)
            // Wrap only when two rows show the chain clearly bigger than one row would.
            let wrapped = twoRows.width > 0 && fitScale(twoRows, in: room) > fitScale(oneRow, in: room) + 0.1
            let size = wrapped ? twoRows : oneRow
            let scale = fitScale(size, in: room)
            ScrollView([.horizontal, .vertical]) {
                ChainView(chain: chain, wrapped: wrapped)
                    .scaleEffect(scale)
                    .frame(width: size.width > 0 ? size.width * scale : nil,
                           height: size.height > 0 ? size.height * scale : nil)
                    .padding(margin)
                    .frame(minWidth: geo.size.width, minHeight: geo.size.height)
            }
            .background {
                // Natural sizes of both layouts, measured off-screen.
                ZStack {
                    ChainView(chain: chain, wrapped: false)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { oneRow = $0 }
                    ChainView(chain: chain, wrapped: true)
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { twoRows = $0 }
                }
                .hidden()
                .accessibilityHidden(true)
            }
        }
    }

    private func fitScale(_ size: CGSize, in room: CGSize) -> CGFloat {
        guard size.width > 0, size.height > 0 else { return 1 }
        return min(1, max(0.7, min(room.width / size.width, room.height / size.height)))
    }
}

struct ChainView: View {
    let chain: SignalChain
    var wrapped = false

    var body: some View {
        Group {
            if wrapped {
                VStack(alignment: .leading, spacing: 28) {
                    HStack(alignment: .center, spacing: 0) { inputToMixer }
                    HStack(alignment: .center, spacing: 0) {
                        Image(systemName: "arrow.turn.down.right")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                            .frame(width: 44)
                            .help("Continues from the mixer")
                        Wire()
                        mixerToOutput
                    }
                }
            } else {
                HStack(alignment: .center, spacing: 0) {
                    inputToMixer
                    Wire()
                    mixerToOutput
                }
            }
        }
        .fixedSize()
    }

    @ViewBuilder private var inputToMixer: some View {
        Endpoint(title: "Input", systemImage: "cable.connector")
        Wire()
        blocks(chain.pre)
        if chain.isDualPath {
            PathJunction(splits: true)
            VStack(alignment: .leading, spacing: 18) {
                PathRow(label: "A", blocks: chain.pathA)
                PathRow(label: "B", blocks: chain.pathB)
            }
            PathJunction(splits: false)
        } else {
            blocks(chain.pathA)
        }
        Endpoint(title: "Mixer", systemImage: "slider.vertical.3")
    }

    @ViewBuilder private var mixerToOutput: some View {
        blocks(chain.post)
        blocks(chain.unplaced)
        Endpoint(title: "Output", systemImage: "speaker.wave.2")
    }

    @ViewBuilder private func blocks(_ list: [Block]) -> some View {
        ForEach(list, id: \.slot) { block in
            BlockCard(block: block)
            Wire()
        }
    }
}

private struct PathRow: View {
    let label: String
    let blocks: [Block]

    var body: some View {
        HStack(spacing: 0) {
            Text(label)
                .font(.caption.weight(.bold))
                .foregroundStyle(.secondary)
                .frame(width: 18)
            Wire()
            ForEach(blocks, id: \.slot) { block in
                BlockCard(block: block)
                Wire()
            }
        }
    }
}

private struct Wire: View {
    var body: some View {
        Rectangle()
            .fill(.secondary.opacity(0.45))
            .frame(width: 22, height: 2)
    }
}

private struct PathJunction: View {
    let splits: Bool
    var body: some View {
        Image(systemName: splits ? "arrow.triangle.branch" : "arrow.triangle.merge")
            .rotationEffect(.degrees(90))
            .font(.title3)
            .foregroundStyle(.secondary)
            .frame(width: 30)
            .help(splits ? "The signal splits into paths A and B" : "Paths A and B meet at the mixer")
    }
}

private struct Endpoint: View {
    let title: String
    let systemImage: String
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: systemImage)
                .font(.title3)
                .frame(width: 40, height: 40)
                .background(Circle().fill(.quaternary))
            Text(title)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 2)
    }
}

struct BlockCard: View {
    @Environment(PedalStore.self) private var store
    let block: Block

    private var isSelected: Bool { store.selectedBlock == block.slot }
    private var isFlashing: Bool { store.isShowingLive && store.recentlyTouched.contains(block.slot) }
    /// Pictures come from POD HD500X Edit; without it the cards stay compact.
    private var showsPicture: Bool { store.catalog.picturedModelCount > 0 }
    /// The kind of block, and for a cab its mic.
    private var cardDetail: String {
        guard block.isCab, !block.isNoCab, let mic = store.displayedPreset?.cabSetting(.mic, block.slot) else {
            return block.kindLabel
        }
        return store.catalog.micName(Int(mic))
    }

    var body: some View {
        Button {
            store.selectedBlock = block.slot
        } label: {
            card
        }
        .buttonStyle(.plain)
        .contextMenu {
            if store.canEdit {
                Button(block.isActive ? "Turn Off" : "Turn On") { store.setActive(block.slot, !block.isActive) }
                Button("Change Model…") {
                    store.selectedBlock = block.slot
                    store.isPickingModel = true
                }
                if !block.isCab {
                    Picker("Footswitch", selection: Binding(
                        get: { block.footswitch },
                        set: { store.setFootswitch(block.slot, $0) }
                    )) {
                        FootswitchChoices()
                    }
                }
            }
        }
        .accessibilityLabel("\(block.slot.description), \(block.modelName(store.catalog)), \(block.kindLabel), \(block.isActive ? "on" : "off")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(block.isActive ? Color.green : Color.secondary.opacity(0.35))
                    .frame(width: 8, height: 8)
                    .shadow(color: block.isActive ? .green.opacity(0.9) : .clear, radius: 3)
                Text(block.slot.description)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 0)
                if let fs = block.footswitchLabel {
                    Text(fs)
                        .font(.caption2.monospaced().weight(.semibold))
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(.quaternary))
                }
            }
            if showsPicture {
                ModelPicture(block: block)
                    .frame(maxWidth: .infinity)
                    .frame(height: 52)
                    .saturation(block.isActive ? 1 : 0.35)
            }
            Text(block.modelName(store.catalog))
                .font(.headline)
                .lineLimit(2)
                .minimumScaleFactor(0.85)
                .fixedSize(horizontal: false, vertical: true)
                .help(String(format: "Model 0x%08X", block.modelType))
            Spacer(minLength: 0)
            Text(cardDetail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(10)
        .frame(width: 136, height: showsPicture ? 152 : 96, alignment: .topLeading)
        .background(
            RoundedRectangle(cornerRadius: 10)
                .fill(block.tint.opacity(block.isActive ? 0.22 : 0.07))
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(isSelected ? Color.accentColor : block.tint.opacity(block.isActive ? 0.6 : 0.25),
                              lineWidth: isSelected ? 2.5 : 1)
        )
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .fill(Color.white.opacity(isFlashing ? 0.18 : 0))
                .allowsHitTesting(false)
        )
        .opacity(block.isActive ? 1 : 0.65)
        .contentShape(RoundedRectangle(cornerRadius: 10))
        .animation(.easeOut(duration: 0.25), value: isFlashing)
        .animation(.easeOut(duration: 0.15), value: block.isActive)
    }
}

// MARK: - Inspector

private struct InspectorView: View {
    @Environment(PedalStore.self) private var store
    let preset: PresetBody

    private var block: Block? {
        guard let slot = store.selectedBlock else { return nil }
        return preset.blocks.first { $0.slot == slot && !$0.isEmpty }
    }

    var body: some View {
        Group {
            if let block {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(block.slot.description)
                            .font(.title3.weight(.semibold))
                        ModelMenu(block: block)
                        Text(block.kindLabel)
                            .foregroundStyle(.secondary)
                        Text(String(format: "0x%08X", block.modelType))
                            .font(.callout.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                        Spacer()
                        if store.showsControls {
                            Toggle(block.isActive ? "On" : "Off", isOn: Binding(
                                get: { block.isActive },
                                set: { store.setActive(block.slot, $0) }
                            ))
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .font(.callout.weight(.medium))
                            .disabled(!store.canEdit)
                            .help("Turn \(block.slot.description) \(block.isActive ? "off" : "on") (⌘B)")
                        } else {
                            Text(block.isActive ? "On" : "Off")
                                .font(.callout.weight(.medium))
                                .foregroundStyle(block.isActive ? .green : .secondary)
                        }
                        if let lane = block.lane {
                            Text(lane.description).foregroundStyle(.secondary)
                        }
                        if store.showsControls, !block.isCab {
                            FootswitchMenu(block: block)
                                .disabled(!store.canEdit)
                        } else if let fs = block.footswitchLabel {
                            Text(fs).font(.callout.monospaced()).foregroundStyle(.secondary)
                        }
                    }
                    HStack(alignment: .top, spacing: 20) {
                        if store.catalog.picturedModelCount > 0 {
                            ModelPicture(block: block)
                                .frame(width: 130, height: 180, alignment: .top)
                                .help("\(block.modelName(store.catalog)), as drawn in POD HD500X Edit")
                        }
                        parameters(of: block)
                    }
                }
            } else {
                VStack(spacing: 6) {
                    Image(systemName: "hand.tap")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Select a block to see its parameters.")
                        .foregroundStyle(.secondary)
                    if store.isShowingLive {
                        Text("Turning a knob on the pedal selects its block here.")
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .frame(height: 300)
    }

    @ViewBuilder private func parameters(of block: Block) -> some View {
        if block.isNoCab {
            Text("No cab: the amp goes to the output without a cab or mic.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if block.isCab {
            ScrollView {
                CabSettingsView(block: block, preset: preset, editable: store.showsControls)
                    .padding(.trailing, 4)
                    .disabled(store.showsControls && !store.canEdit)
            }
        } else if block.parameters.isEmpty {
            Text("This block has no parameters.")
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 250, maximum: 340), spacing: 24, alignment: .top)],
                          alignment: .leading, spacing: 14) {
                    ForEach(block.namedParameters(store.catalog), id: \.parameter.id) { item in
                        ParameterRow(block: block, parameter: item.parameter, name: item.name,
                                     tint: block.tint, editable: store.showsControls)
                            .disabled(store.showsControls && !store.canEdit)
                    }
                }
                .id("\(block.slot)-\(block.modelType)") // fresh rows (and fields) for another block or model
                .padding(.trailing, 4)
            }
        }
    }
}

/// Which footswitch turns the block on and off, as on the pedal's footswitch screen.
/// None, FS1–FS8 and the EXP toe switch, tagged with their numbers on the pedal.
private struct FootswitchChoices: View {
    var body: some View {
        Text("None").tag(UInt8(0))
        ForEach(UInt8(1)...UInt8(8), id: \.self) { Text("FS\($0)").tag($0) }
        Text("EXP toe switch").tag(UInt8(9))
    }
}

private struct FootswitchMenu: View {
    @Environment(PedalStore.self) private var store
    let block: Block

    var body: some View {
        Menu {
            Picker("Footswitch", selection: Binding(
                get: { block.footswitch },
                set: { store.setFootswitch(block.slot, $0) }
            )) {
                FootswitchChoices()
            }
            .pickerStyle(.inline)
        } label: {
            Text(block.footswitchLabel ?? "No FS").font(.callout.monospaced())
        }
        .menuStyle(.borderlessButton)
        .fixedSize()
        .foregroundStyle(.secondary)
        .help("The footswitch that turns this block on and off")
    }
}

// MARK: - Footswitches

/// The pedal's footswitches for the sound playing now, laid out as on the pedal: FS1–FS4 on top,
/// BANK ▼, A–D (FS5–FS8) and BANK ▲ below, the expression pedal's toe switch beside them. Lit as
/// the pedal lights them; clicking one presses it, and presses on the pedal show here too.
private struct FootswitchPanel: View {
    @Environment(PedalStore.self) private var store
    /// FS5–FS8 choose presets A–D (the pedal's preset mode), or switch blocks like FS1–FS4.
    @AppStorage("footswitches5to8ChoosePresets") private var choosesPresets = true

    var body: some View {
        HStack(spacing: 12) {
            Grid(horizontalSpacing: 8, verticalSpacing: 6) {
                GridRow {
                    BankDisplay()
                    ForEach(UInt8(1)...UInt8(4), id: \.self) { FootswitchButton(footswitch: $0) }
                    TapButton()
                    FootswitchButton(footswitch: 9)
                        .frame(width: 180)
                }
                GridRow {
                    BankStepButton(offset: -1, choosesPresets: choosesPresets)
                    if choosesPresets {
                        ForEach(0..<4, id: \.self) { PresetSwitchButton(letter: $0) }
                    } else {
                        ForEach(UInt8(5)...UInt8(8), id: \.self) { FootswitchButton(footswitch: $0) }
                    }
                    BankStepButton(offset: 1, choosesPresets: choosesPresets)
                    FiveToEightButton(choosesPresets: $choosesPresets)
                        .frame(width: 180)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Footswitches")
        // A–D show the bank's names: read the setlist if they aren't known yet.
        .onChange(of: store.shownBank, initial: true) { _, bank in
            guard choosesPresets, let bank,
                  (0..<4).contains(where: { bank.location($0).flatMap(store.presetName) == nil }) else { return }
            store.loadSetlist(bank.set)
        }
    }
}

private extension View {
    /// A footswitch's face: lit in `tint` while on; dashed while the pedal waits for a choice.
    func switchFace(isOn: Bool, tint: Color, waiting: Bool = false, alignment: Alignment = .leading) -> some View {
        self
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: alignment)
            .background(RoundedRectangle(cornerRadius: 8)
                .fill(isOn ? AnyShapeStyle(tint.opacity(0.16)) : AnyShapeStyle(.quinary)))
            .overlay(RoundedRectangle(cornerRadius: 8)
                .strokeBorder(waiting ? Color.accentColor.opacity(0.8) : isOn ? tint.opacity(0.55) : Color.primary.opacity(0.08),
                              style: StrokeStyle(lineWidth: 1, dash: waiting ? [4, 3] : [])))
            .contentShape(RoundedRectangle(cornerRadius: 8))
    }
}

private struct SwitchLight: View {
    let isOn: Bool
    let tint: Color

    var body: some View {
        Circle()
            .fill(isOn ? AnyShapeStyle(tint) : AnyShapeStyle(.quaternary))
            .frame(width: 9, height: 9)
            .shadow(color: isOn ? tint.opacity(0.9) : .clear, radius: 4)
    }
}

/// The small caption on a switch: "FS1", "TOE", "BANK".
private func switchCaption(_ text: String) -> some View {
    Text(text)
        .font(.caption2.monospaced().weight(.semibold))
        .foregroundStyle(.secondary)
}

private struct FootswitchButton: View {
    @Environment(PedalStore.self) private var store
    let footswitch: UInt8

    var body: some View {
        let blocks = store.blocks(onFootswitch: footswitch)
        let isOn = blocks.contains(where: \.isActive)
        let tint = blocks.first(where: \.isActive)?.tint ?? blocks.first?.tint ?? .gray
        Button {
            store.press(footswitch: footswitch)
        } label: {
            HStack(spacing: 8) {
                SwitchLight(isOn: isOn, tint: tint)
                VStack(alignment: .leading, spacing: 0) {
                    switchCaption(footswitch == 9 ? "TOE" : "FS\(footswitch)")
                    label(blocks)
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                }
                Spacer(minLength: 0)
            }
            .switchFace(isOn: isOn, tint: tint)
        }
        .buttonStyle(FootswitchPressStyle())
        .disabled(blocks.isEmpty || !store.canEdit)
        .help(help(blocks))
        .accessibilityLabel(accessibilityText(blocks, isOn: isOn))
    }

    /// The names of the blocks on it, those switched off dimmed.
    private func label(_ blocks: [Block]) -> Text {
        guard !blocks.isEmpty else { return Text("—").foregroundStyle(.tertiary) }
        return blocks.enumerated().reduce(Text("")) { text, item in
            let name = Text(item.element.modelName(store.catalog))
                .foregroundStyle(item.element.isActive ? .primary : .secondary)
            return item.offset == 0 ? name : text + Text(" + ").foregroundStyle(.tertiary) + name
        }
    }

    private func help(_ blocks: [Block]) -> String {
        let key = "⌘\(footswitch)"
        let switchName = footswitch == 9 ? "The expression pedal's toe switch" : "FS\(footswitch)"
        guard !blocks.isEmpty else {
            return "Nothing is on \(footswitch == 9 ? "the toe switch" : "FS\(footswitch)"). Right-click a block › Footswitch to put it here."
        }
        let names = blocks.map { $0.modelName(store.catalog) }.joined(separator: " and ")
        return "\(switchName) turns \(names) on and off (\(key))"
    }

    private func accessibilityText(_ blocks: [Block], isOn: Bool) -> String {
        let name = footswitch == 9 ? "Toe switch" : "FS\(footswitch)"
        guard !blocks.isEmpty else { return "\(name), nothing assigned" }
        return "\(name), \(blocks.map { $0.modelName(store.catalog) }.joined(separator: ", ")), \(isOn ? "on" : "off")"
    }
}

/// FS5–FS8 in preset mode: A–D of the shown bank. The one playing is lit; while a bank picked with
/// BANK ▼/▲ waits for a choice, they're dashed and show that bank's presets.
private struct PresetSwitchButton: View {
    @Environment(PedalStore.self) private var store
    let letter: Int

    var body: some View {
        let destination = store.shownBank?.location(letter)
        let isPlaying = destination != nil && destination == store.location
        let isWaiting = store.pendingBank != nil
        let name = destination.flatMap(store.presetName)
        Button {
            store.choosePreset(letter)
        } label: {
            HStack(spacing: 8) {
                SwitchLight(isOn: isPlaying, tint: .green)
                VStack(alignment: .leading, spacing: 0) {
                    switchCaption("\(Bank.letters[letter]) · \(destination?.bankName ?? "–")")
                    Text(name ?? "…")
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                        .foregroundStyle(destination.map(store.isNameCurrent) == true ? .primary : .secondary)
                }
                Spacer(minLength: 0)
            }
            .switchFace(isOn: isPlaying, tint: .green, waiting: isWaiting)
        }
        .buttonStyle(FootswitchPressStyle())
        .disabled(destination == nil || !store.canEditLive)
        .help(destination.map { location in
            isPlaying ? "\(location.bankName) is playing (FS\(letter + 5), ⌘\(letter + 5))"
                      : "Play \(location.bankName)\(name.map { " “\($0)”" } ?? "") (FS\(letter + 5), ⌘\(letter + 5))"
        } ?? "")
        .accessibilityLabel("\(Bank.letters[letter]), \(destination?.bankName ?? ""), \(name ?? "unknown")\(isPlaying ? ", playing" : "")")
    }
}

/// The bank A–D choose from. Blinks while a bank picked with BANK ▼/▲ waits for A–D, as the
/// pedal's display does; clicking it then stays in the bank playing.
private struct BankDisplay: View {
    @Environment(PedalStore.self) private var store

    var body: some View {
        let pending = store.pendingBank
        Button {
            store.pendingBank = nil
        } label: {
            VStack(spacing: 0) {
                switchCaption("BANK")
                TimelineView(.periodic(from: .now, by: 0.45)) { context in
                    let dim = pending != nil && Int(context.date.timeIntervalSinceReferenceDate / 0.45) % 2 == 1
                    Text(store.shownBank.map { "\($0.number)" } ?? "–")
                        .font(.title3.monospacedDigit().weight(.semibold))
                        .foregroundStyle(pending != nil ? Color.accentColor : .primary)
                        .opacity(dim ? 0.3 : 1)
                }
            }
            .frame(width: 44)
            .switchFace(isOn: false, tint: .gray, waiting: pending != nil, alignment: .center)
        }
        .buttonStyle(FootswitchPressStyle())
        .disabled(pending == nil)
        .help(pending.map { "Bank \($0.number) is waiting for A–D, as on the pedal. Click to stay in bank \(store.location.map { Bank($0).number } ?? 1)." }
              ?? "The bank playing now")
        .accessibilityLabel(pending.map { "Bank \($0.number), waiting for a preset" } ?? "Bank \(store.shownBank?.number ?? 0)")
    }
}

/// BANK ▼ and BANK ▲. With FS5–FS8 on presets, they pick a bank and wait for A–D, as on the pedal;
/// with FS5–FS8 on blocks, they step to the previous or next preset.
private struct BankStepButton: View {
    @Environment(PedalStore.self) private var store
    let offset: Int
    let choosesPresets: Bool

    var body: some View {
        Button {
            if choosesPresets {
                store.stepBank(offset)
            } else if let destination = store.neighbour(offset) {
                store.requestPlay(destination)
            }
        } label: {
            VStack(spacing: 1) {
                Image(systemName: offset < 0 ? "chevron.down" : "chevron.up")
                    .font(.callout.weight(.bold))
                switchCaption(choosesPresets ? "BANK" : "PRESET")
            }
            .frame(width: 44)
            .switchFace(isOn: false, tint: .gray, alignment: .center)
        }
        .buttonStyle(FootswitchPressStyle())
        .disabled(store.location == nil || !store.canEditLive)
        .help(choosesPresets
              ? (offset < 0 ? "Bank Down (⌥⌘↓): pick the bank below, then A–D" : "Bank Up (⌥⌘↑): pick the bank above, then A–D")
              : (offset < 0 ? "Previous preset (⌘[)" : "Next preset (⌘])"))
        .accessibilityLabel(choosesPresets ? (offset < 0 ? "Bank down" : "Bank up") : (offset < 0 ? "Previous preset" : "Next preset"))
    }
}

/// TAP: tap it in time to set the tempo, as on the pedal. Its light flashes on the beat.
private struct TapButton: View {
    @Environment(PedalStore.self) private var store

    var body: some View {
        let bpm = store.live?.tempo
        Button {
            store.tap()
        } label: {
            VStack(spacing: 1) {
                HStack(spacing: 4) {
                    if let bpm {
                        BeatLight(bpm: bpm, anchor: store.lastTap)
                    }
                    switchCaption("TAP")
                }
                Text(bpm.map(Tempo.text) ?? "–")
                    .font(.callout.monospacedDigit().weight(.semibold))
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
            }
            .frame(width: 44)
            .switchFace(isOn: false, tint: .red, alignment: .center)
        }
        .buttonStyle(FootswitchPressStyle())
        .disabled(!store.canEdit)
        .contextMenu {
            Button("Set Tempo…") { store.isSettingTempo = true }
        }
        .help("Tap in time to set the tempo (⌘T); right-click to type one. \(bpm.map { "Now \(Tempo.text($0)) BPM." } ?? "")")
        .accessibilityLabel("Tap tempo, \(bpm.map { "\(Tempo.text($0)) BPM" } ?? "")")
    }
}

/// The TAP light: on for the first part of every beat, counted from the last tap.
private struct BeatLight: View {
    let bpm: Float
    let anchor: Date?

    var body: some View {
        let beat = 60 / Double(max(bpm, 1))
        let start = anchor ?? Date(timeIntervalSinceReferenceDate: 0)
        TimelineView(.periodic(from: start, by: beat / 4)) { context in
            let elapsed = context.date.timeIntervalSince(start)
            let phase = elapsed / beat - (elapsed / beat).rounded(.down)
            Circle()
                .fill(phase < 0.25 ? AnyShapeStyle(Color.red) : AnyShapeStyle(.quaternary))
                .frame(width: 6, height: 6)
                .shadow(color: phase < 0.25 ? .red.opacity(0.9) : .clear, radius: 3)
        }
        .accessibilityHidden(true)
    }
}

/// Chooses what FS5–FS8 do here: presets A–D (as in the pedal's preset mode) or blocks.
private struct FiveToEightButton: View {
    @Binding var choosesPresets: Bool

    var body: some View {
        Button {
            choosesPresets.toggle()
        } label: {
            HStack(spacing: 8) {
                Image(systemName: choosesPresets ? "square.grid.2x2" : "switch.2")
                    .foregroundStyle(.secondary)
                    .frame(width: 14)
                VStack(alignment: .leading, spacing: 0) {
                    switchCaption("FS5–8")
                    Text(choosesPresets ? "Presets A–D" : "Switch blocks")
                        .font(.callout.weight(.medium))
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .switchFace(isOn: false, tint: .gray)
        }
        .buttonStyle(FootswitchPressStyle())
        .help(choosesPresets
              ? "FS5–FS8 choose presets A–D here. Click to make them switch blocks instead (the pedal's own setting doesn't change)."
              : "FS5–FS8 switch blocks here. Click to make them choose presets A–D instead.")
        .accessibilityLabel(choosesPresets ? "FS5 to FS8 choose presets" : "FS5 to FS8 switch blocks")
    }
}

private struct FootswitchPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .brightness(configuration.isPressed ? -0.05 : 0)
            .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
    }
}

// MARK: - Status bar

struct StatusBar: View {
    @Environment(PedalStore.self) private var store
    @Environment(AgentService.self) private var agents

    var body: some View {
        HStack(spacing: 14) {
            if let location = store.location {
                Label("\(store.setlistTitle(location.set)) · \(location.bankName)", systemImage: "music.note.list")
                    .labelStyle(.titleAndIcon)
            }
            ForEach(store.expression.keys.sorted(), id: \.self) { pedal in
                HStack(spacing: 6) {
                    Text("EXP \(pedal)")
                    ProgressView(value: Double(store.expression[pedal] ?? 0))
                        .frame(width: 70)
                        .animation(.easeOut(duration: 0.1), value: store.expression[pedal])
                }
                .help("Expression pedal position")
            }
            Spacer()
            if agents.clientCount > 0 {
                Button {
                    agents.isShowingSetup = true
                } label: {
                    Label(agents.clientCount == 1 ? "AI agent connected" : "\(agents.clientCount) AI agents connected",
                          systemImage: "sparkles")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.purple)
                .help("An AI agent can change the sound playing now. Its changes appear here and in Activity.")
            }
            if let last = store.events.last {
                Text(last.text)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .padding(.horizontal, 14)
        .frame(height: 28)
        .background(.bar)
    }
}
