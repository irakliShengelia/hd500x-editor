import HD500XKit
import SwiftUI
import UniformTypeIdentifiers

struct SidebarView: View {
    @Environment(PedalStore.self) private var store
    @State private var expanded: Set<Int> = []
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    private var isSearching: Bool { !query.trimmingCharacters(in: .whitespaces).isEmpty }
    private var found: [PresetLocation] { PresetSearch.matches(query, names: store.knownNames) }

    var body: some View {
        List(selection: Binding(get: { store.selection }, set: { store.select($0) })) {
            Section("Pedal") {
                HStack(spacing: 10) {
                    Image(systemName: "waveform")
                        .foregroundStyle(.tint)
                        .frame(width: 18)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("Now Playing")
                        Text(nowPlayingSubtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.vertical, 2)
                .tag(PresetSelection.live)
            }

            if store.connection.isConnected {
                if isSearching {
                    searchResults
                } else {
                    setlists
                }
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .top, spacing: 0) { searchField }
        .onChange(of: store.isFindingPreset) { _, asked in
            guard asked else { return }
            searchFocused = true
            store.isFindingPreset = false
        }
        .onChange(of: isSearching) { _, searching in
            // Names remembered from before show at once; the pedal is read for current ones.
            if searching { store.readAllNames() }
        }
        .contextMenu(forSelectionType: PresetSelection.self) { items in
            if case .stored(let location)? = items.first, items.count == 1 {
                Button(location == store.location ? "Show Now Playing" : "Play on Pedal") { play(location) }
                    .disabled(store.isWriting)
                if isSearching {
                    Button("Show in Setlist") { reveal(location) }
                }
                Divider()
            }
            if let item = items.first, items.count == 1 {
                Button("Copy") { store.copyPreset(item) }
                    .disabled(store.preset(for: item) == nil)
                Button(store.pasteTitle) { store.pastePreset(into: item) }
                    .disabled(!store.canEditLive)
            }
        } primaryAction: { items in
            // Double-click (or Return in the list) plays the preset, asking first if edits would be lost.
            if case .stored(let location)? = items.first, items.count == 1 { play(location) }
        }
        // ⌘C and ⌘V while the list has the focus copy and paste presets.
        .onCopyCommand {
            store.copyPreset()
            return []
        }
        .onPasteCommand(of: [UTType(exportedAs: PedalStore.presetPasteboardType.rawValue), .fileURL]) { _ in
            store.pastePreset()
        }
        // Reconnecting empties the cache: fill the setlists that are open again.
        .onChange(of: store.connection.isConnected) { _, connected in
            if connected {
                expanded.forEach(store.loadSetlist)
                if isSearching { store.readAllNames() }
            }
        }
    }

    @ViewBuilder private var setlists: some View {
        Section("Setlists") {
            ForEach(0..<PresetLocation.setCount, id: \.self) { set in
                DisclosureGroup(isExpanded: expansion(set)) {
                    ForEach(0..<PresetLocation.presetsPerSet, id: \.self) { preset in
                        if let location = PresetLocation(set: set, preset: preset) {
                            PresetRow(location: location)
                                .tag(PresetSelection.stored(location))
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        Text("\(set + 1)")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 14, alignment: .trailing)
                        Text(store.setlistTitle(set))
                            .lineLimit(1)
                        Spacer(minLength: 4)
                        if store.loadingSetlists.contains(set) {
                            ProgressView().controlSize(.small)
                        } else if store.location?.set == set {
                            Image(systemName: "speaker.wave.2.fill")
                                .font(.caption)
                                .foregroundStyle(.tint)
                                .help("The pedal is playing a preset from this setlist")
                        }
                    }
                    .contextMenu {
                        Button("Rename Setlist…") { store.renamingSetlist = set }
                    }
                }
            }
        }
    }

    /// Type to find presets by name or place ("3D", "1:3D"). ↑ and ↓ step through the results
    /// (showing each), Return plays the one shown, Esc clears.
    private var searchField: some View {
        HStack(spacing: 6) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Find Presets", text: $query)
                .textFieldStyle(.plain)
                .focused($searchFocused)
                .onSubmit(submit)
                .onKeyPress(.downArrow) { step(1) }
                .onKeyPress(.upArrow) { step(-1) }
                .onKeyPress(.escape) {
                    guard !query.isEmpty else { return .ignored }
                    query = ""
                    return .handled
                }
                .accessibilityLabel("Find presets")
                .help("Find presets by name in every setlist (⌘F). ↑↓ step through them, Return plays one.")
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 5)
        .background(RoundedRectangle(cornerRadius: 7).fill(.quaternary))
        .overlay(RoundedRectangle(cornerRadius: 7)
            .strokeBorder(Color.accentColor.opacity(searchFocused ? 0.8 : 0), lineWidth: 2))
        .padding(.horizontal, 10)
        .padding(.top, 4)
        .padding(.bottom, 6)
        .disabled(!store.connection.isConnected)
    }

    /// The result shown now, if any.
    private var shownResult: PresetLocation? {
        if case .stored(let location)? = store.selection, found.contains(location) { return location }
        return nil
    }

    private func step(_ offset: Int) -> KeyPress.Result {
        guard isSearching else { return .ignored }
        let found = self.found
        guard !found.isEmpty else { return .handled }
        let next: PresetLocation
        if let shown = shownResult, let i = found.firstIndex(of: shown) {
            next = found[min(max(i + offset, 0), found.count - 1)]
        } else {
            next = offset > 0 ? found[0] : found[found.count - 1]
        }
        store.select(.stored(next))
        return .handled
    }

    /// Return: plays the result shown, or shows the first one.
    private func submit() {
        if let shown = shownResult {
            play(shown)
        } else if let first = found.first {
            store.select(.stored(first))
        }
    }

    @ViewBuilder private var searchResults: some View {
        let found = self.found
        let bySet = Dictionary(grouping: found, by: \.set)
        ForEach(bySet.keys.sorted(), id: \.self) { set in
            Section("\(set + 1) · \(store.setlistTitle(set))") {
                ForEach(bySet[set] ?? [], id: \.self) { location in
                    PresetRow(location: location, highlight: query)
                        .tag(PresetSelection.stored(location))
                }
            }
        }
        Section {
            if store.isReadingAllNames {
                HStack(spacing: 8) {
                    ProgressView(value: store.namesReadFraction)
                        .progressViewStyle(.circular)
                        .controlSize(.small)
                    Text(found.isEmpty ? "Searching the pedal…" : "Still reading the pedal…")
                        .foregroundStyle(.secondary)
                }
                .font(.callout)
                .selectionDisabled()
            } else if found.isEmpty {
                Text("No presets match “\(query.trimmingCharacters(in: .whitespaces))”.")
                    .foregroundStyle(.secondary)
                    .font(.callout)
                    .selectionDisabled()
            } else {
                Text(found.count == 1 ? "1 preset · double-click to play" : "\(found.count) presets · double-click to play")
                    .foregroundStyle(.tertiary)
                    .font(.caption)
                    .selectionDisabled()
            }
        }
    }

    private var nowPlayingSubtitle: String {
        guard let live = store.live else { return "—" }
        let place = store.location.map { "\($0.bankName) · " } ?? ""
        return place + (live.name.isEmpty ? "Untitled" : live.name)
    }

    private func play(_ location: PresetLocation) {
        if location == store.location {
            store.select(.live)
        } else {
            store.requestPlay(location)
        }
    }

    /// Leaves the search with the preset shown in its open setlist.
    private func reveal(_ location: PresetLocation) {
        query = ""
        expanded.insert(location.set)
        store.loadSetlist(location.set)
        store.select(.stored(location))
    }

    /// Expanding a setlist reads its 64 preset names from the pedal (a few seconds).
    private func expansion(_ set: Int) -> Binding<Bool> {
        Binding(
            get: { expanded.contains(set) },
            set: { open in
                if open {
                    expanded.insert(set)
                    store.loadSetlist(set)
                } else {
                    expanded.remove(set)
                }
            }
        )
    }
}

private struct PresetRow: View {
    @Environment(PedalStore.self) private var store
    let location: PresetLocation
    var highlight: String = ""

    var body: some View {
        HStack(spacing: 8) {
            Text(location.bankName)
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(width: 30, alignment: .leading)
            if let name = store.presetName(at: location) {
                Text(highlighted(name.isEmpty ? "Untitled" : name))
                    .lineLimit(1)
                    // Remembered from before, not read from the pedal yet this time.
                    .foregroundStyle(store.isNameCurrent(at: location) ? .primary : .secondary)
            } else {
                Text("…")
                    .foregroundStyle(.tertiary)
            }
            Spacer(minLength: 4)
            if store.location == location {
                Image(systemName: "speaker.wave.2.fill")
                    .font(.caption)
                    .foregroundStyle(.tint)
                    .accessibilityLabel("Playing now")
            }
        }
        .help(store.isNameCurrent(at: location) || store.presetName(at: location) == nil
              ? "" : "Name remembered from before; reading the pedal to check it")
    }

    private func highlighted(_ name: String) -> AttributedString {
        var text = AttributedString(name)
        guard !highlight.isEmpty else { return text }
        for range in PresetSearch.highlights(of: highlight, in: name) {
            if let found = Range(range, in: text) {
                text[found].inlinePresentationIntent = .stronglyEmphasized
            }
        }
        return text
    }
}
