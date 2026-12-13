import AppKit
import HD500XKit
import SwiftUI

@main
struct HD500XEditorApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @State private var store: PedalStore
    @State private var agents: AgentService
    @AppStorage("showsFootswitches") private var showsFootswitches = true
    @AppStorage("footswitches5to8ChoosePresets") private var choosesPresets = true

    init() {
        let store = PedalStore()
        _store = State(initialValue: store)
        _agents = State(initialValue: AgentService(store: store))
    }

    var body: some Scene {
        Window("HD500X Editor", id: "main") {
            ContentView()
                .environment(store)
                .environment(agents)
                .frame(minWidth: 1000, minHeight: 640)
        }
        .defaultSize(width: 1240, height: 780)
        .commands {
            CommandGroup(replacing: .undoRedo) {
                Button(store.undoName.map { "Undo \($0)" } ?? "Undo") { undo(redo: false) }
                    .keyboardShortcut("z")
                Button(store.redoName.map { "Redo \($0)" } ?? "Redo") { undo(redo: true) }
                    .keyboardShortcut("z", modifiers: [.command, .shift])
            }
            CommandGroup(after: .pasteboard) {
                Divider()
                Button(store.preset(for: store.selection).map { "Copy Preset “\($0.name)”" } ?? "Copy Preset") {
                    store.copyPreset()
                }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(store.preset(for: store.selection) == nil)
                Button(pasteTitle) { store.pastePreset() }
                    .keyboardShortcut("v", modifiers: [.command, .option])
                    .disabled(!store.canEditLive || store.selection == nil)
                Divider()
                Button("Find Preset…") { store.isFindingPreset = true }
                    .keyboardShortcut("f")
                    .disabled(!store.connection.isConnected)
            }
            CommandGroup(replacing: .newItem) {
                Button("Open Preset File…") { openPresetFile() }
                    .keyboardShortcut("o")
                    .disabled(!store.connection.isConnected || store.live == nil)
                Button("Show Replaced Presets") { showFolder("Replaced") }
                Button("Show Backups") { showFolder("Backups") }
            }
            CommandMenu("Pedal") {
                Button("Reload") { store.reload() }
                    .keyboardShortcut("r")
                    .disabled(!store.connection.isConnected)
                Divider()
                Button("Previous Preset") { store.neighbour(-1).map(store.requestPlay) }
                    .keyboardShortcut("[")
                    .disabled(!store.canEdit || store.location == nil)
                Button("Next Preset") { store.neighbour(1).map(store.requestPlay) }
                    .keyboardShortcut("]")
                    .disabled(!store.canEdit || store.location == nil)
                Button(store.pendingBank.map { "Bank Down (Bank \($0.stepped(-1).number))" } ?? "Bank Down") { store.stepBank(-1) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
                    .disabled(!choosesPresets || !store.canEditLive || store.location == nil)
                Button(store.pendingBank.map { "Bank Up (Bank \($0.stepped(1).number))" } ?? "Bank Up") { store.stepBank(1) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                    .disabled(!choosesPresets || !store.canEditLive || store.location == nil)
                Button("Tap Tempo") { store.tap() }
                    .keyboardShortcut("t")
                    .disabled(!store.canEdit)
                Button("Set Tempo…") { store.isSettingTempo = true }
                    .disabled(!store.canEdit)
                Menu("Footswitches") {
                    ForEach(UInt8(1)...UInt8(9), id: \.self) { footswitch in
                        if choosesPresets, (5...8).contains(footswitch) {
                            Button(presetTitle(Int(footswitch) - 5)) { store.choosePreset(Int(footswitch) - 5) }
                                .keyboardShortcut(KeyEquivalent(Character(String(footswitch))))
                                .disabled(!store.canEditLive || store.shownBank == nil)
                        } else {
                            Button(footswitchTitle(footswitch)) { store.press(footswitch: footswitch) }
                                .keyboardShortcut(KeyEquivalent(Character(String(footswitch))))
                                .disabled(!store.canEdit || store.blocks(onFootswitch: footswitch).isEmpty)
                        }
                    }
                    Divider()
                    Picker("FS5–FS8", selection: $choosesPresets) {
                        Text("Choose Presets A–D").tag(true)
                        Text("Switch Blocks").tag(false)
                    }
                    .pickerStyle(.inline)
                }
                Divider()
                Button("Save to Pedal") { store.save() }
                    .keyboardShortcut("s")
                    .disabled(!store.canEdit || store.location == nil)
                Button("Save to Another Slot…") { store.isChoosingSaveSlot = true }
                    .keyboardShortcut("s", modifiers: [.command, .shift])
                    .disabled(!store.canEdit)
                Button("Revert Changes") { store.revert() }
                    .disabled(!store.canEdit || !store.hasUnsavedChanges)
                Button("Rename…") { store.isRenaming = true }
                    .disabled(!store.canEdit)
                Button("Rename Setlist…") { store.renamingSetlist = store.currentSetlist }
                    .disabled(!store.connection.isConnected || store.currentSetlist == nil)
                Divider()
                Button("Back Up All Presets") { store.backUp() }
                    .keyboardShortcut("b", modifiers: [.command, .shift])
                    .disabled(!store.connection.isConnected || store.backupProgress != nil || store.isRestoringBackup)
                Menu("Restore Backup") {
                    ForEach(store.recentBackups.prefix(12), id: \.directory) { backup in
                        Button(PedalStore.menuTitle(of: backup)) { store.chooseBackupToRestore(backup.directory) }
                    }
                    if !store.recentBackups.isEmpty { Divider() }
                    Button("Choose Folder…") { chooseBackup() }
                }
                .disabled(store.restoreRefusal != nil)
                Divider()
                Button("AI Agents…") { agents.isShowingSetup = true }
            }
            CommandMenu("Block") {
                Button("Previous Block") { store.selectBlock(-1) }
                    .keyboardShortcut(.leftArrow, modifiers: [.command, .option])
                    .disabled(store.displayedPreset == nil)
                Button("Next Block") { store.selectBlock(1) }
                    .keyboardShortcut(.rightArrow, modifiers: [.command, .option])
                    .disabled(store.displayedPreset == nil)
                Divider()
                Button(store.selectedBlockInfo?.isActive == true ? "Turn Off" : "Turn On") {
                    if let block = store.selectedBlockInfo { store.setActive(block.slot, !block.isActive) }
                }
                .keyboardShortcut("b")
                .disabled(!store.canEdit || store.selectedBlockInfo == nil)
                Button("Change Model…") { store.isPickingModel = true }
                    .keyboardShortcut("m", modifiers: [.command, .shift])
                    .disabled(!store.canEdit || store.selectedBlockInfo == nil)
            }
            CommandGroup(after: .sidebar) {
                Toggle("Show Footswitches", isOn: $showsFootswitches)
            }
        }
    }

    /// "FS3 · Echo", "Toe Switch · Wah".
    @MainActor private func footswitchTitle(_ footswitch: UInt8) -> String {
        let names = store.blocks(onFootswitch: footswitch).map { $0.modelName(store.catalog) }
        let name = PedalStore.footswitchName(footswitch)
        return names.isEmpty ? name : "\(name) · \(names.joined(separator: " + "))"
    }

    /// "A · Clean Platter (7A)", for FS5–FS8 choosing presets.
    @MainActor private func presetTitle(_ letter: Int) -> String {
        guard let location = store.shownBank?.location(letter) else { return Bank.letters[letter] }
        let name = store.presetName(at: location).map { "\($0) " } ?? ""
        return "\(Bank.letters[letter]) · \(name)(\(location.bankName))"
    }

    /// ⌘Z: while typing in a field, undo the typing; otherwise undo the last edit to the sound.
    @MainActor private func undo(redo: Bool) {
        if let editor = NSApp.keyWindow?.firstResponder as? NSTextView, let manager = editor.undoManager,
           redo ? manager.canRedo : manager.canUndo {
            redo ? manager.redo() : manager.undo()
        } else {
            _ = redo ? store.redo() : store.undo()
        }
    }

    /// Picks a saved preset to play: replaced versions and backups are in Documents › HD500X Editor.
    @MainActor private func openPresetFile() {
        let panel = NSOpenPanel()
        panel.title = "Play a Saved Preset"
        panel.message = "Choose a 4096-byte preset file, e.g. from Replaced or Backups. It replaces the sound playing now; nothing is stored until you save."
        panel.prompt = "Play on Pedal"
        panel.allowsMultipleSelection = false
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [.init(filenameExtension: "bin") ?? .data]
        panel.directoryURL = Self.editorFolder
        if panel.runModal() == .OK, let url = panel.url { store.requestAudition(url) }
    }

    /// "Paste “Lead Solo” into 8:16D", "Paste Preset into Now Playing".
    @MainActor private var pasteTitle: String {
        switch store.selection {
        case .live?: "\(store.pasteTitle) into Now Playing"
        case .stored(let location)?: "\(store.pasteTitle) into \(location.set + 1):\(location.bankName)"
        case nil: store.pasteTitle
        }
    }

    /// Picks a backup folder to restore (Documents › HD500X Editor › Backups).
    @MainActor private func chooseBackup() {
        let panel = NSOpenPanel()
        panel.title = "Restore a Backup"
        panel.message = "Choose a backup folder. Next you pick the setlists to restore; nothing changes until then."
        panel.prompt = "Choose"
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        try? FileManager.default.createDirectory(at: PedalStore.backupsDirectory, withIntermediateDirectories: true)
        panel.directoryURL = PedalStore.backupsDirectory
        if panel.runModal() == .OK, let url = panel.url { store.chooseBackupToRestore(url) }
    }

    private func showFolder(_ name: String) {
        let folder = Self.editorFolder.appendingPathComponent(name, isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        NSWorkspace.shared.open(folder)
    }

    private static var editorFolder: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HD500X Editor", isDirectory: true)
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed when launched as a bare executable (swift run) rather than from the .app bundle.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

}
