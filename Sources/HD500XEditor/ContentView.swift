import AppKit
import HD500XKit
import SwiftUI

struct ContentView: View {
    @Environment(PedalStore.self) private var store
    @Environment(AgentService.self) private var agents
    @State private var showingActivity = false
    @State private var newName = ""

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 230, ideal: 260, max: 340)
        } detail: {
            DetailView()
        }
        .toolbar {
            ToolbarItem(placement: .navigation) {
                ConnectionBadge(connection: store.connection)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if let restore = store.restoreStatus {
                    ProgressView(value: restore.fraction) {
                        Text(restore.text)
                            .font(.caption)
                    }
                    .frame(width: 160)
                }
                if let progress = store.backupProgress {
                    ProgressView(value: progress) {
                        Text("Backing up \(Int(progress * 512))/512")
                            .font(.caption)
                    }
                    .frame(width: 160)
                }
                Button {
                    store.reload()
                } label: {
                    Label("Reload", systemImage: "arrow.clockwise")
                }
                .help("Read the selected preset from the pedal again")
                .disabled(!store.connection.isConnected)

                Button {
                    store.backUp()
                } label: {
                    Label("Back Up", systemImage: "externaldrive.badge.timemachine")
                }
                .help("Save all 512 presets to Documents/HD500X Editor/Backups (read-only, about 30 s)")
                .disabled(!store.connection.isConnected || store.backupProgress != nil || store.isRestoringBackup)

                Button {
                    showingActivity.toggle()
                } label: {
                    Label("Activity", systemImage: "list.bullet.rectangle")
                }
                .help("What the pedal reported")
                .popover(isPresented: $showingActivity, arrowEdge: .bottom) {
                    ActivityView()
                }
            }
        }
        .alert("Backup saved", isPresented: Binding(
            get: { store.finishedBackup != nil },
            set: { if !$0 { store.finishedBackup = nil } }
        ), presenting: store.finishedBackup) { backup in
            Button("Show in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([backup.directory])
            }
            Button("OK", role: .cancel) {}
        } message: { backup in
            Text(backup.isComplete
                 ? "All \(backup.presetCount) presets were saved to \(backup.directory.path)."
                 : "Only \(backup.presetCount) presets were saved: \(backup.error ?? "unknown error").")
        }
        .alert("Rename Preset", isPresented: Binding(
            get: { store.isRenaming },
            set: { store.isRenaming = $0 }
        )) {
            TextField("Name", text: $newName)
            Button("Rename") { store.rename(to: newName) }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Up to 16 characters. Save afterwards to keep the name on the pedal.")
        }
        .onChange(of: store.isRenaming) { if store.isRenaming { newName = store.live?.name ?? "" } }
        .modifier(RenameSetlistAlert())
        .modifier(RestoreBackupPresentation())
        .modifier(SetTempoAlert())
        .sheet(isPresented: Binding(
            get: { agents.isShowingSetup },
            set: { agents.isShowingSetup = $0 }
        )) {
            AgentSetupSheet()
        }
        .sheet(isPresented: Binding(
            get: { store.isChoosingSaveSlot },
            set: { store.isChoosingSaveSlot = $0 }
        )) {
            SaveToSlotSheet()
        }
        .confirmationDialog("Discard your changes to “\(store.live?.name ?? "")”?", isPresented: Binding(
            get: { store.pendingPlay != nil },
            set: { if !$0 { store.pendingPlay = nil } }
        ), presenting: store.pendingPlay) { location in
            Button("Discard and Switch", role: .destructive) { store.play(location) }
            Button("Cancel", role: .cancel) {}
        } message: { location in
            Text(store.hasUnsavedChanges
                 ? "Switching to \(location.shortDescription) throws away the unsaved changes on the pedal."
                 : "The saved copy of this preset couldn't be read, so any unsaved changes on the pedal would be lost by switching to \(location.shortDescription).")
        }
        .confirmationDialog("Discard your changes to “\(store.live?.name ?? "")”?", isPresented: Binding(
            get: { store.pendingAudition != nil },
            set: { if !$0 { store.pendingAudition = nil } }
        ), presenting: store.pendingAudition) { url in
            Button("Discard and Play File", role: .destructive) { store.audition(url) }
            Button("Cancel", role: .cancel) {}
        } message: { url in
            Text("Playing \(url.lastPathComponent) replaces the sound on the pedal, including any unsaved changes.")
        }
        .alert("Something went wrong", isPresented: Binding(
            get: { store.errorMessage != nil },
            set: { if !$0 { store.errorMessage = nil } }
        )) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.errorMessage ?? "")
        }
    }
}

struct ConnectionBadge: View {
    let connection: PedalStore.Connection

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 8, height: 8)
            Text(text)
                .font(.callout)
                .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 6)
        .accessibilityElement(children: .combine)
    }

    private var color: Color {
        switch connection {
        case .connected: return .green
        case .connecting: return .yellow
        case .waitingForPedal, .busy: return .orange
        case .failed: return .red
        }
    }

    private var text: String {
        switch connection {
        case .connected(let model): return model
        case .connecting: return "Connecting…"
        case .waitingForPedal: return "No pedal"
        case .busy: return "Pedal in use"
        case .failed: return "Not connected"
        }
    }
}

struct ActivityView: View {
    @Environment(PedalStore.self) private var store

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Activity")
                    .font(.headline)
                Spacer()
                Text(namesNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .help(namesHelp)
            }
            .padding(12)
            Divider()
            if store.events.isEmpty {
                Text("Turn a knob or press a footswitch on the pedal.")
                    .foregroundStyle(.secondary)
                    .padding(12)
            } else {
                ScrollViewReader { proxy in
                    List(store.events) { event in
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Text(event.time, format: .dateTime.hour().minute().second())
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Text(event.text)
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                        .id(event.id)
                    }
                    .onAppear { proxy.scrollTo(store.events.last?.id, anchor: .bottom) }
                    .onChange(of: store.events.last?.id) { _, id in proxy.scrollTo(id, anchor: .bottom) }
                }
            }
        }
        .frame(width: 420, height: 380)
    }

    private var namesNote: String {
        switch store.catalog.source {
        case .builtIn: return "Model names unavailable"
        case .lineSixEditor(_, let version): return "Names from POD HD500X Edit \(version)"
        }
    }

    private var namesHelp: String {
        switch store.catalog.source {
        case .builtIn:
            return "Install Line 6 POD HD500X Edit to see model and parameter names. It doesn't need to run."
        case .lineSixEditor(let path, _):
            return "Model and parameter names are read from \(path). Nothing is copied or changed."
        }
    }
}

/// Asks for a setlist's new name (Pedal › Rename Setlist…, or right-click a setlist).
private struct RenameSetlistAlert: ViewModifier {
    @Environment(PedalStore.self) private var store
    @State private var name = ""
    @State private var set = 0

    func body(content: Content) -> some View {
        content
            .alert("Rename Setlist \(set + 1)", isPresented: Binding(
                get: { store.renamingSetlist != nil },
                set: { if !$0 { store.renamingSetlist = nil } }
            )) {
                TextField("Name", text: $name)
                Button("Rename") { store.renameSetlist(set, to: name) }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("Up to 16 characters. The pedal keeps the new name at once.")
            }
            .onChange(of: store.renamingSetlist) { _, renaming in
                guard let renaming else { return }
                set = renaming
                name = store.setlistNames[renaming]
            }
    }
}

/// Asks for an exact tempo (Pedal › Set Tempo…, or right-click TAP).
private struct SetTempoAlert: ViewModifier {
    @Environment(PedalStore.self) private var store
    @State private var text = ""

    func body(content: Content) -> some View {
        content
            .alert("Set Tempo", isPresented: Binding(
                get: { store.isSettingTempo },
                set: { store.isSettingTempo = $0 }
            )) {
                TextField("BPM", text: $text)
                Button("Set") {
                    if let bpm = Float(text.replacingOccurrences(of: ",", with: ".").filter { "0123456789.".contains($0) }) {
                        store.setTempo(bpm)
                    }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("30 to 240 BPM. Delays and modulations with TEMPO SYNC follow it. Save to keep it.")
            }
            .onChange(of: store.isSettingTempo) { _, showing in
                if showing { text = store.live.map { Tempo.text($0.tempo) } ?? "" }
            }
    }
}

/// The Restore Backup sheet, and what a restore did.
private struct RestoreBackupPresentation: ViewModifier {
    @Environment(PedalStore.self) private var store

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: Binding(
                get: { store.restoreCandidate != nil },
                set: { if !$0 { store.restoreCandidate = nil } }
            )) {
                if let backup = store.restoreCandidate {
                    RestoreBackupSheet(backup: backup)
                }
            }
            .alert(store.finishedRestore?.error == nil ? "Backup Restored" : "Restore Stopped", isPresented: Binding(
                get: { store.finishedRestore != nil },
                set: { if !$0 { store.finishedRestore = nil } }
            ), presenting: store.finishedRestore) { restore in
                Button("Show Previous Presets") {
                    NSWorkspace.shared.activateFileViewerSelecting([restore.previous])
                }
                Button("OK", role: .cancel) {}
            } message: { restore in
                Text(PedalStore.summary(of: restore)
                     + " What the pedal had before is in Backups › \(restore.previous.lastPathComponent).")
            }
    }
}

/// Picks the setlists to restore from a backup, and says what restoring does.
struct RestoreBackupSheet: View {
    @Environment(PedalStore.self) private var store
    let backup: SavedBackup
    @State private var chosen: Set<Int> = []

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 3) {
                Text("Restore Backup")
                    .font(.title2.weight(.semibold))
                Text(subtitle)
                    .foregroundStyle(.secondary)
                if let note = backup.note {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
            VStack(spacing: 0) {
                ForEach(backup.setlists, id: \.self) { set in
                    Toggle(isOn: Binding(
                        get: { chosen.contains(set) },
                        set: { if $0 { chosen.insert(set) } else { chosen.remove(set) } }
                    )) {
                        setlistRow(set)
                    }
                    .toggleStyle(.checkbox)
                    .padding(.vertical, 6)
                    if set != backup.setlists.last { Divider() }
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 2)
            .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))

            Text("Presets that already match are left alone. Before anything is written, the pedal’s presets in these setlists are saved to Backups, so you can put them back the same way. Each preset written is read back to check it. It takes about 4 s a setlist, plus a moment for each preset that changes.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if store.hasUnsavedChanges, let current = store.location?.set, chosen.contains(current) {
                Label("“\(store.live?.name ?? "The preset playing")” has unsaved changes. They’re lost if the backup has a different version of it.",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.callout)
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Button(chosen.count == backup.setlists.count ? "Select None" : "Select All") {
                    chosen = chosen.count == backup.setlists.count ? [] : Set(backup.setlists)
                }
                Spacer()
                Button("Cancel", role: .cancel) { store.restoreCandidate = nil }
                    .keyboardShortcut(.cancelAction)
                Button(chosen.count == backup.setlists.count ? "Restore All" : "Restore \(chosen.count) Setlist\(chosen.count == 1 ? "" : "s")") {
                    store.restore(backup, setlists: chosen.sorted())
                }
                .keyboardShortcut(.defaultAction)
                .disabled(chosen.isEmpty || store.restoreRefusal != nil)
            }
        }
        .padding(20)
        .frame(width: 470)
        .onAppear { chosen = Set(backup.setlists) }
    }

    private var subtitle: String {
        var parts: [String] = []
        if let created = backup.created { parts.append(created.formatted(date: .abbreviated, time: .shortened)) }
        parts.append("\(backup.presets.count) presets")
        parts.append(backup.directory.lastPathComponent)
        return parts.joined(separator: " · ")
    }

    private func setlistRow(_ set: Int) -> some View {
        let name = backup.setlistNames[set]
        let now = store.setlistNames[set]
        return HStack(spacing: 8) {
            Text("\(set + 1)")
                .monospacedDigit()
                .foregroundStyle(.secondary)
                .frame(width: 14, alignment: .trailing)
            Text(name.isEmpty ? "Setlist \(set + 1)" : name)
            if !name.isEmpty, !now.isEmpty, name != now {
                Text("now “\(now)”")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Text("\(backup.presetCount(inSetlist: set)) presets")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }
}
