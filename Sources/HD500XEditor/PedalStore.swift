import AppKit
import Foundation
import HD500XKit
import Observation

/// What the sidebar has selected: the sound on the pedal now, or a stored preset.
enum PresetSelection: Hashable {
    case live
    case stored(PresetLocation)
}

struct LoggedEvent: Identifiable {
    let id = UUID()
    let time: Date
    let text: String
    /// Consecutive events with the same key (e.g. one knob sweeping) collapse into one line.
    let key: String?
}

/// App state. Edits go to the sound playing now (the edit buffer), as if made on the pedal; only
/// `save` and `save(to:)` change the pedal's stored presets, and they keep what they replace.
///
/// Every call to the pedal runs on `worker`, one at a time, so the UI never blocks. Results and
/// pushed events are applied on the main actor.
@MainActor @Observable
final class PedalStore {
    enum Connection: Equatable {
        case connecting
        case waitingForPedal
        case busy
        case connected(String)
        case failed(String)

        var isConnected: Bool { if case .connected = self { return true } else { return false } }
    }

    private(set) var connection: Connection = .connecting
    fileprivate(set) var location: PresetLocation? {
        didSet { if location != oldValue { pendingBank = nil } }
    }
    private(set) var setlistNames = [String](repeating: "", count: PresetLocation.setCount)
    /// Mirror of the pedal's edit buffer, kept in sync from pushed events.
    private(set) var live: PresetBody?
    /// Stored presets read so far (by browsing, searching or a backup).
    fileprivate(set) var stored: [PresetLocation: PresetBody] = [:] {
        didSet { rememberNames() }
    }
    private(set) var loadingSetlists: Set<Int> = []
    /// Every preset name seen, this launch or before (kept in Application Support), for search
    /// and for setlists not read again yet. A name read from the pedal replaces the remembered one.
    private(set) var knownNames: [PresetLocation: String] = PresetNameCache.load(from: PedalStore.namesFile).names
    /// Search is reading every setlist from the pedal so its results are current.
    private(set) var isReadingAllNames = false
    @ObservationIgnored private var nameReadQueue: [Int] = []
    @ObservationIgnored private var nameReadSet: Int?
    @ObservationIgnored private var namesSaveScheduled = false
    private(set) var expression: [UInt32: Float] = [:]
    private(set) var events: [LoggedEvent] = []
    /// Blocks changed on the pedal in the last moment, for a brief highlight.
    private(set) var recentlyTouched: Set<BlockSlot> = []
    private(set) var backupProgress: Double?
    /// Model and parameter names; Line 6's come from POD HD500X Edit when it's installed.
    private(set) var catalog: ModelCatalog = .builtIn
    /// A save, revert, rename or preset switch is in progress.
    fileprivate(set) var isWriting = false
    var finishedBackup: BackupResult?
    var errorMessage: String?

    /// Requests from menus and views, shown by ContentView.
    var isRenaming = false
    /// The setlist the Rename Setlist alert is for.
    var renamingSetlist: Int?
    /// Shows the Set Tempo prompt.
    var isSettingTempo = false
    var isChoosingSaveSlot = false
    /// A preset to switch to once the user agrees to discard unsaved edits.
    var pendingPlay: PresetLocation?

    var selection: PresetSelection? = .live
    var selectedBlock: BlockSlot? {
        didSet { if selectedBlock != oldValue { isPickingModel = false } }
    }

    @ObservationIgnored fileprivate var pod: POD?
    @ObservationIgnored private let worker = DispatchQueue(label: "hd500x.app.pod")
    @ObservationIgnored private var isConnecting = false
    @ObservationIgnored private var pendingSetlist: Int?
    @ObservationIgnored private var reloadScheduled = false
    @ObservationIgnored private var touchGeneration: [BlockSlot: Int] = [:]
    @ObservationIgnored private var watchdog: Timer?
    @ObservationIgnored private var pendingKnobs: [KnobKey: Float] = [:]
    @ObservationIgnored private var knobsInFlight = false
    /// The batch being sent now (see `setLive`).
    @ObservationIgnored private var inFlightKnobs: [KnobKey: Float] = [:]

    /// Undo history for the sound playing now (see Undo.swift).
    var history = UndoHistory()
    /// Undo or redo is putting values back: don't record them as new edits.
    @ObservationIgnored var isRestoring = false
    /// The pedal is switching presets: what it reports until the new sound arrives isn't an edit.
    @ObservationIgnored private var isChangingPreset = false

    /// A knob, heel/toe position or cab setting waiting to be sent.
    private struct KnobKey: Hashable {
        let slot: BlockSlot
        let id: UInt32
        var field: PODEvent.ParameterField = .value
        var cab: CabSetting? = nil
    }

    /// Where a save keeps the preset it replaces.
    static let replacedDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HD500X Editor/Replaced", isDirectory: true)

    init() {
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let catalog = ModelCatalog.load()
            Self.onMain { self?.catalog = catalog }
        }
        connect()
        watchdog = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.checkConnection() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.pod?.close() }
        }
    }

    // MARK: Derived

    var displayedPreset: PresetBody? {
        switch selection {
        case .live?, nil: return live
        case .stored(let location)?: return stored[location]
        }
    }

    var isShowingLive: Bool { selection == nil || selection == .live }

    /// The sound playing now can be changed from the window (it's the one shown).
    var canEdit: Bool { isShowingLive && canEditLive }

    /// The window shows controls for the sound playing now; they're disabled while a write runs
    /// (`canEdit`), rather than swapped for read-only values, so nothing jumps.
    var showsControls: Bool { isShowingLive && pod != nil && live != nil }

    /// The inspector's model list is open (⇧⌘M).
    var isPickingModel = false
    /// ⌘F: put the cursor in the sidebar's search field.
    var isFindingPreset = false

    /// The selected block, if it's in the sound shown.
    var selectedBlockInfo: Block? {
        guard let slot = selectedBlock else { return nil }
        return displayedPreset?.blocks.first { $0.slot == slot && !$0.isEmpty }
    }

    /// Selects the block before (-1) or after (+1) the selected one, in signal order.
    func selectBlock(_ step: Int) {
        guard let preset = displayedPreset else { return }
        let chain = SignalChain(preset)
        let order = (chain.pre + chain.pathA + chain.pathB + chain.post + chain.unplaced).map(\.slot)
        guard !order.isEmpty else { return }
        guard let current = selectedBlock, let i = order.firstIndex(of: current) else {
            selectedBlock = step > 0 ? order.first : order.last
            return
        }
        selectedBlock = order[min(max(i + step, 0), order.count - 1)]
    }

    /// The sound playing now can be changed (by the window or an AI agent).
    var canEditLive: Bool { pod != nil && live != nil && !isWriting && !isRestoringBackup }

    /// The sound playing now has edits its slot doesn't (switch states and pedal positions don't count).
    var hasUnsavedChanges: Bool {
        guard let live, let location, let saved = stored[location] else { return false }
        return !live.hasSameSettings(as: saved)
    }

    /// The saved copy of the slot playing now hasn't been read (yet), so whether there are unsaved
    /// changes isn't known.
    var savedCopyMissing: Bool {
        guard live != nil, let location else { return false }
        return stored[location] == nil
    }

    /// Switching presets could lose edits: there are some, or there's no saved copy to tell.
    var mayLoseChanges: Bool { hasUnsavedChanges || savedCopyMissing }

    func setlistTitle(_ set: Int) -> String {
        let name = setlistNames[set]
        return name.isEmpty ? "Setlist \(set + 1)" : name
    }

    // MARK: Connection

    func connect() {
        guard pod == nil, !isConnecting else { return }
        isConnecting = true
        if case .failed = connection { connection = .connecting }
        worker.async { [weak self] in
            let pod: POD
            do {
                pod = try POD()
            } catch {
                Self.onMain { self?.connectFailed(error) }
                return
            }
            do {
                let location = try pod.currentLocation()
                let names = (0..<PresetLocation.setCount).map { (try? pod.readSetName($0)) ?? "" }
                let live = try pod.readEditBuffer()
                let saved = location.flatMap { try? pod.readPreset(at: $0) }
                Self.onMain {
                    if let location, let saved { self?.stored[location] = saved }
                    self?.didConnect(pod, location: location, names: names, live: live)
                }
            } catch {
                pod.close()
                Self.onMain { self?.connectFailed(error) }
            }
        }
    }

    private func didConnect(_ pod: POD, location: PresetLocation?, names: [String], live: PresetBody) {
        isConnecting = false
        self.pod = pod
        self.location = location
        self.setlistNames = names
        self.live = live
        connection = .connected(pod.model.description)
        logText("Connected to \(pod.model)")
        refreshRecentBackups()
        pod.onEvent { [weak self] event in
            Self.onMain { self?.handle(event) }
        }
        // Without the slot's saved copy, Edited can't be worked out: try again.
        if let location, stored[location] == nil { read(location) }
        // A stored preset shown before the pedal went away.
        if case .stored(let shown)? = selection, shown != location { read(shown) }
    }

    private func connectFailed(_ error: Error) {
        isConnecting = false
        switch error {
        case TransportError.noDevice: connection = .waitingForPedal
        case TransportError.exclusiveAccess: connection = .busy
        default: connection = .failed("\(error)")
        }
        // Keep trying: the pedal may be plugged in, switched on or released by another app later.
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            MainActor.assumeIsolated { self?.connect() }
        }
    }

    private func checkConnection() {
        guard let pod, pod.transport.isClosed else { return }
        self.pod = nil
        live = nil
        location = nil
        stored = [:]
        // Values for the old connection's sound must not reach whatever plays after reconnecting.
        clearUndo()
        pendingKnobs = [:]
        inFlightKnobs = [:]
        knobsInFlight = false
        pendingPlay = nil
        expression = [:]
        loadingSetlists = []
        isReadingAllNames = false
        nameReadQueue = []
        nameReadSet = nil
        connection = .waitingForPedal
        logText("Pedal disconnected")
        connect()
    }

    // MARK: Reading

    /// Re-reads whatever is selected.
    func reload() {
        switch selection {
        case .stored(let location)?:
            stored[location] = nil
            read(location)
        default:
            reloadLive()
        }
    }

    func select(_ selection: PresetSelection?) {
        self.selection = selection
        if case .stored(let location)? = selection, stored[location] == nil { read(location) }
    }

    func loadSetlist(_ set: Int) {
        guard let pod, !loadingSetlists.contains(set) else { return }
        let missing = (0..<PresetLocation.presetsPerSet)
            .compactMap { PresetLocation(set: set, preset: $0) }
            .filter { stored[$0] == nil }
        guard !missing.isEmpty else { return }
        loadingSetlists.insert(set)
        loadNext(missing[...], of: set, from: pod)
    }

    /// One read per worker job, so knob turns and saves don't wait behind a whole setlist.
    private func loadNext(_ remaining: ArraySlice<PresetLocation>, of set: Int, from pod: POD) {
        guard let location = remaining.first, self.pod === pod else { finishedSetlist(set); return }
        guard stored[location] == nil else { loadNext(remaining.dropFirst(), of: set, from: pod); return }
        worker.async { [weak self] in
            let body = try? pod.readPreset(at: location)
            Self.onMain {
                guard let self else { return }
                guard let body else { self.finishedSetlist(set); return }
                self.stored[location] = body
                self.loadNext(remaining.dropFirst(), of: set, from: pod)
            }
        }
    }

    private func finishedSetlist(_ set: Int) {
        loadingSetlists.remove(set)
        if set == nameReadSet {
            nameReadSet = nil
            readNextSetlistForNames()
        }
    }

    // MARK: Preset names and search

    /// Where preset names are remembered between launches.
    static let namesFile = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HD500X Editor/preset-names.json")

    /// A preset's name: as read from the pedal now, or as remembered.
    func presetName(at location: PresetLocation) -> String? {
        stored[location]?.name ?? knownNames[location]
    }

    /// The name was read from the pedal this time (not only remembered).
    func isNameCurrent(at location: PresetLocation) -> Bool { stored[location] != nil }

    /// Reads every setlist not read yet, one after another, so search covers the whole pedal.
    /// Reads go one preset at a time, so editing carries on meanwhile.
    func readAllNames() {
        guard pod != nil, !isReadingAllNames else { return }
        nameReadQueue = (0..<PresetLocation.setCount).filter { !isSetlistRead($0) }
        guard !nameReadQueue.isEmpty else { return }
        isReadingAllNames = true
        readNextSetlistForNames()
    }

    /// How much of the pedal has been read this time, 0…1.
    var namesReadFraction: Double {
        Double(stored.count) / Double(PresetLocation.setCount * PresetLocation.presetsPerSet)
    }

    private func isSetlistRead(_ set: Int) -> Bool {
        (0..<PresetLocation.presetsPerSet).allSatisfy { p in PresetLocation(set: set, preset: p).map { stored[$0] != nil } ?? true }
    }

    private func readNextSetlistForNames() {
        guard nameReadSet == nil else { return }
        while let set = nameReadQueue.first {
            nameReadQueue.removeFirst()
            guard !isSetlistRead(set), pod != nil else { continue }
            nameReadSet = set
            if loadingSetlists.contains(set) { return } // already on its way (the setlist was opened)
            loadSetlist(set)
            if !loadingSetlists.contains(set) { nameReadSet = nil; continue }
            return
        }
        isReadingAllNames = false
    }

    private func rememberNames() {
        var changed = false
        for (location, body) in stored where knownNames[location] != body.name {
            knownNames[location] = body.name
            changed = true
        }
        guard changed, !namesSaveScheduled else { return }
        namesSaveScheduled = true
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
            guard let self else { return }
            self.namesSaveScheduled = false
            try? PresetNameCache(names: self.knownNames).save(to: Self.namesFile)
        }
    }

    private func read(_ location: PresetLocation) {
        guard let pod else { return }
        worker.async { [weak self] in
            let result = Result { try pod.readPreset(at: location) }
            Self.onMain {
                switch result {
                case .success(let body): self?.stored[location] = body
                case .failure(let error): self?.errorMessage = "Couldn't read \(location): \(error)"
                }
            }
        }
    }

    private func reloadLive() {
        guard let pod else { return }
        worker.async { [weak self] in
            guard let body = try? pod.readEditBuffer() else { return }
            Self.onMain { self?.setLive(body) }
        }
    }

    /// Takes a freshly read edit buffer, keeping knob values that haven't reached the pedal yet.
    fileprivate func setLive(_ body: PresetBody) {
        var body = body
        // Values on their way (a read queued before them answers with the old ones), then waiting ones.
        for (key, value) in inFlightKnobs.merging(pendingKnobs, uniquingKeysWith: { $1 }) {
            if let cab = key.cab {
                body.setCabSetting(cab, key.slot, value: value)
            } else {
                body.setParameter(key.slot, id: key.id, field: key.field, value: value)
            }
        }
        live = body
        isChangingPreset = false // a sound read in full: whatever switch was under way is over
    }

    private func scheduleLiveReload(after delay: TimeInterval = 0.3) {
        guard !reloadScheduled else { return }
        reloadScheduled = true
        // Model changes arrive with a burst of follow-up messages; read once they've settled.
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            MainActor.assumeIsolated {
                self?.reloadScheduled = false
                self?.reloadLive()
            }
        }
    }

    // MARK: Editing the sound playing now

    /// Turns a knob. The mirror changes at once; the pedal gets the latest value as fast as USB allows.
    func setParameter(_ slot: BlockSlot, id: UInt32, value: Float) {
        guard canEditLive else { return }
        recordUndo(currentValue(.parameter(slot, id: id, field: .value, raw: 0)),
                   name: parameterLabel(slot, id), key: LiveValue.knobKey(slot, id))
        live?.setParameter(slot, id: id, rawValue: value.bitPattern)
        pendingKnobs[KnobKey(slot: slot, id: id)] = value
        if !knobsInFlight { sendPendingKnobs() }
    }

    /// Sets where a knob sits with its expression pedal at heel or toe. Sent like a knob turn.
    func setPedalPosition(_ slot: BlockSlot, id: UInt32, field: PODEvent.ParameterField, value: Float) {
        guard canEditLive, field != .value else { return }
        recordUndo(currentValue(.parameter(slot, id: id, field: field, raw: 0)),
                   name: "\(parameterLabel(slot, id)) \(field == .heel ? "Heel" : "Toe")", key: LiveValue.knobKey(slot, id, field))
        live?.setParameter(slot, id: id, field: field, value: value)
        pendingKnobs[KnobKey(slot: slot, id: id, field: field)] = value
        if !knobsInFlight { sendPendingKnobs() }
    }

    /// Changes a cab's mic (0–7) or one of its tone settings (0…1). Sent like a knob turn.
    func setCabSetting(_ slot: BlockSlot, _ setting: CabSetting, value: Float) {
        guard canEditLive, slot.cabPath != nil else { return }
        recordUndo(currentValue(.cab(slot, setting, 0)), name: catalog.name(of: setting), key: "\(slot) \(setting)")
        live?.setCabSetting(setting, slot, value: value)
        pendingKnobs[KnobKey(slot: slot, id: 0, cab: setting)] = value
        if setting.isMic { logText("\(slot) · \(catalog.name(of: .mic)) \(catalog.micName(Int(value)))") }
        if !knobsInFlight { sendPendingKnobs() }
    }

    /// A cab setting as saved in the slot the sound playing now came from, while the cab keeps its model.
    func savedCabSetting(_ slot: BlockSlot, _ setting: CabSetting, model: UInt32) -> Float? {
        guard isShowingLive, let location, let saved = stored[location],
              saved.blocks.first(where: { $0.slot == slot })?.modelType == model else { return nil }
        return saved.cabSetting(setting, slot)
    }

    /// Makes a knob follow an expression pedal (0 none, 1 EXP 1, 2 EXP 2), or no pedal.
    func setController(_ slot: BlockSlot, id: UInt32, controller: UInt8) {
        guard canEditLive, let pod else { return }
        recordUndo(currentValue(.controller(slot, id: id, 0)), name: "\(parameterLabel(slot, id)) Pedal")
        live?.setController(slot, id: id, controller: controller)
        logText("\(slot) · \(parameterLabel(slot, id)) follows \(controller == 0 ? "no pedal" : "EXP \(controller)")")
        worker.async { [weak self] in
            do { try pod.setController(slot, id: id, controller: controller) } catch {
                Self.onMain { self?.errorMessage = "Couldn't assign the pedal: \(error)" }
            }
        }
    }

    /// Sets a whole-number parameter (ids 0x3F0018nn, e.g. The harmonizer's KEY).
    func setInteger(_ slot: BlockSlot, id: UInt32, value: Int32) {
        guard canEditLive else { return }
        agentSetInteger(slot, id: id, value: value)
    }

    /// A parameter as saved in the slot the sound playing now came from, while that block keeps its model.
    func savedParameter(_ slot: BlockSlot, id: UInt32, model: UInt32) -> Parameter? {
        guard isShowingLive, let location, let saved = stored[location],
              let block = saved.blocks.first(where: { $0.slot == slot }), block.modelType == model else { return nil }
        return catalog.allParameters(of: block).first { $0.id == id }
    }

    /// Puts one parameter back as saved: its value, pedal assignment and heel/toe positions.
    func revertParameter(_ slot: BlockSlot, to saved: Parameter, from current: Parameter) {
        guard canEditLive, saved.id == current.id else { return }
        beginUndoGroup("Revert \(parameterLabel(slot, saved.id))")
        defer { endUndoGroup() }
        if saved.controller != current.controller {
            setController(slot, id: saved.id, controller: saved.controller)
        }
        if saved.heel != current.heel { setPedalPosition(slot, id: saved.id, field: .heel, value: saved.heel) }
        if saved.toe != current.toe { setPedalPosition(slot, id: saved.id, field: .toe, value: saved.toe) }
        guard saved.rawValue != current.rawValue, saved.controller == 0 || saved.isInteger else { return }
        if saved.isInteger {
            setInteger(slot, id: saved.id, value: saved.intValue)
        } else {
            setParameter(slot, id: saved.id, value: saved.value)
        }
    }

    private func parameterLabel(_ slot: BlockSlot, _ id: UInt32) -> String {
        live?.blocks.first { $0.slot == slot }.flatMap { catalog.parameterName(id, model: $0.modelType) }
            ?? String(format: "parameter 0x%08X", id)
    }

    fileprivate func sendPendingKnobs() {
        guard let pod, !pendingKnobs.isEmpty else { knobsInFlight = false; return }
        let batch = pendingKnobs
        pendingKnobs = [:]
        inFlightKnobs = batch
        knobsInFlight = true
        worker.async { [weak self] in
            var failure: Error?
            for (key, value) in batch {
                do {
                    if let cab = key.cab {
                        try pod.setCabSetting(cab, key.slot, value: value)
                    } else if key.field == .value {
                        try pod.setParameter(key.slot, id: key.id, value: value)
                    } else {
                        try pod.setParameter(key.slot, id: key.id, field: key.field, value: value)
                    }
                } catch { failure = error; break }
            }
            Self.onMain {
                guard let self else { return }
                self.inFlightKnobs = [:]
                if let failure {
                    self.errorMessage = "Couldn't change the pedal: \(failure)"
                    self.reloadLive() // the rest of the batch didn't go: show what the pedal has
                }
                self.sendPendingKnobs() // whatever moved while this batch was being sent
            }
        }
    }

    func setActive(_ slot: BlockSlot, _ on: Bool) {
        guard canEditLive, let pod else { return }
        recordUndo(currentValue(.active(slot, on)), name: "\(slot) \(on ? "On" : "Off")")
        live?.setActive(slot, on)
        worker.async { [weak self] in
            do { try pod.setBlockActive(slot, on) } catch {
                Self.onMain { self?.errorMessage = "Couldn't switch \(slot): \(error)" }
            }
        }
        // An amp takes its cab with it, which the pedal doesn't report: read the result back.
        if slot == .ampA || slot == .ampB { scheduleLiveReload() }
    }

    /// Picks the footswitch that turns a block on and off: 0 none, 1–8 FS1–FS8, 9 the EXP toe switch.
    func setFootswitch(_ slot: BlockSlot, _ footswitch: UInt8) {
        guard canEditLive, let pod, footswitch <= 9 else { return }
        recordUndo(currentValue(.footswitch(slot, 0)), name: "\(slot) Footswitch")
        live?.setFootswitch(slot, footswitch)
        worker.async { [weak self] in
            do { try pod.setFootswitch(slot, footswitch) } catch {
                Self.onMain { self?.errorMessage = "Couldn't assign \(slot)'s footswitch: \(error)" }
            }
        }
    }

    // MARK: Footswitches

    /// The blocks a footswitch turns on and off in the sound playing now (1–8 FS1–FS8, 9 the
    /// expression pedal's toe switch), in signal order. Cabs go with their amp.
    func blocks(onFootswitch footswitch: UInt8) -> [Block] {
        live?.blocks.filter { $0.footswitch == footswitch && !$0.isCab && !$0.isEmpty } ?? []
    }

    /// Presses a footswitch, as on the pedal: each block on it changes state (so two blocks, one
    /// on and one off, swap). One step to undo.
    func press(footswitch: UInt8) {
        let blocks = blocks(onFootswitch: footswitch)
        guard canEditLive, !blocks.isEmpty else { return }
        beginUndoGroup(Self.footswitchName(footswitch))
        for block in blocks { setActive(block.slot, !block.isActive) }
        endUndoGroup()
    }

    static func footswitchName(_ footswitch: UInt8) -> String {
        footswitch == 9 ? "Toe Switch" : "FS\(footswitch)"
    }

    // MARK: Tempo

    private var tapTempo = TapTempo()
    /// When the last tap landed: the TAP light flashes in time with it.
    private(set) var lastTap: Date?
    static let tempoKey = "tempo"

    /// A tap on the TAP switch (or ⌘T). From the second tap on, the tempo follows the taps; a pause
    /// of more than 2.5 s starts again. Taps in a row are one undo step.
    func tap() {
        guard canEditLive else { return }
        let now = Date()
        lastTap = now
        if let bpm = tapTempo.tap(at: now.timeIntervalSinceReferenceDate) { setTempo(bpm) }
    }

    /// Sets the tempo of the sound playing now (30–240 BPM). Delays and modulations with TEMPO SYNC
    /// follow it. It's part of the sound, like a knob: save to keep it.
    func setTempo(_ bpm: Float) {
        guard canEditLive, let pod, let live else { return }
        let bpm = Tempo.clamped(bpm)
        guard bpm != live.tempo else { return }
        recordUndo(.tempo(live.tempo), name: "Tempo", key: Self.tempoKey)
        self.live?.setTempo(bpm)
        worker.async { [weak self] in
            do { try pod.setTempo(bpm) } catch {
                Self.onMain { self?.errorMessage = "Couldn't set the tempo: \(error)" }
            }
        }
    }

    // MARK: Banks

    /// A bank picked with Bank Up or Bank Down whose preset isn't chosen yet (the pedal's display
    /// blinks meanwhile). Choosing A–D plays from it; changing presets any other way forgets it.
    var pendingBank: Bank?

    /// The bank A–D choose from: the one picked with Bank Up or Down, else the one playing.
    var shownBank: Bank? { pendingBank ?? location.map(Bank.init) }

    /// Bank Up (+1) or Bank Down (−1), wrapping within the setlist as the pedal does. Nothing plays
    /// until A–D is chosen; stepping back to the bank playing cancels.
    func stepBank(_ offset: Int) {
        guard let bank = shownBank else { return }
        let next = bank.stepped(offset)
        pendingBank = next == location.map(Bank.init) ? nil : next
    }

    /// Plays preset A–D (0–3) of the shown bank, asking first if edits would be lost.
    func choosePreset(_ letter: Int) {
        guard let destination = shownBank?.location(letter) else { return }
        if destination == location {
            pendingBank = nil
        } else {
            requestPlay(destination)
        }
    }

    // MARK: Setlists

    /// The setlist the selection belongs to, else the one playing.
    var currentSetlist: Int? {
        if case .stored(let location)? = selection { return location.set }
        return location?.set
    }

    /// Renames a setlist on the pedal. Setlist names aren't part of any preset, so the new name
    /// is kept at once; it's read back to check.
    func renameSetlist(_ set: Int, to name: String) {
        let name = SetlistName.storable(name)
        guard let pod, (0..<PresetLocation.setCount).contains(set), !name.isEmpty, name != setlistNames[set] else { return }
        let old = setlistTitle(set)
        worker.async { [weak self] in
            do {
                let stored = try pod.renameSet(set, to: name)
                Self.onMain {
                    self?.setlistNames[set] = stored
                    self?.logText("Renamed setlist \(set + 1) from “\(old)” to “\(stored)”")
                }
            } catch {
                Self.onMain { self?.errorMessage = "Couldn't rename setlist \(set + 1): \(error)" }
            }
        }
    }

    /// Changes a block's model. The pedal resets the block's knobs to the new model's defaults.
    func setModel(_ slot: BlockSlot, modelType: UInt32) {
        guard canEdit, let pod else { return }
        recordUndo(live.map(LiveValue.body), name: "\(slot) Model")
        logText("\(slot) → \(catalog.name(ofModel: modelType) ?? String(format: "model 0x%08X", modelType))")
        worker.async { [weak self] in
            do { try pod.setModel(slot, modelType: modelType) } catch {
                Self.onMain { self?.errorMessage = "Couldn't change \(slot)'s model: \(error)" }
            }
        }
        scheduleLiveReload(after: 0.4)
    }

    /// Renames the sound playing now (save to keep the name).
    func rename(to name: String) {
        let name = PresetBody.storableName(name)
        guard canEdit, !name.isEmpty else { return }
        recordUndo(live.map { .name($0.name) }, name: "Rename")
        replaceLive(renamedTo: name)
    }

    /// Renames the sound playing now without recording it (see `rename(to:)`).
    func replaceLive(renamedTo name: String) {
        write("Renamed to “\(name)”") { pod in
            var body = try pod.readEditBuffer()
            body.setName(name)
            try pod.loadIntoEditBuffer(body)
            return body
        }
    }

    /// Puts a whole sound on the pedal in place of the one playing (undoing a model change or revert).
    func replaceLive(with body: PresetBody) {
        guard pod != nil, !isWriting else { return }
        pendingKnobs = [:] // the sound replaces them
        write(nil) { pod in
            try pod.loadIntoEditBuffer(body)
            return try pod.readEditBuffer()
        }
    }

    /// Stores the sound playing now in its slot, like SAVE on the pedal.
    func save() {
        guard let location else { return }
        save(to: location)
    }

    /// Stores the sound playing now in `destination`. What was there is kept in `replacedDirectory`.
    func save(to destination: PresetLocation) {
        guard canEdit else { return }
        let keep = Self.replacedDirectory
        let home = location
        let history = self.history
        write(nil) { [weak self] pod in
            let saved = try Self.store(on: pod, at: destination, home: home, keepingPreviousIn: keep)
            Self.onMain {
                guard let self else { return }
                self.stored[destination] = saved.stored
                self.follow(saved, to: destination, history: history)
                self.logText("Saved “\(saved.stored.name)” to \(destination.shortDescription). The version it replaced is in Documents › HD500X Editor › Replaced › \(saved.replaced.lastPathComponent)")
            }
            return saved.playing
        }
    }

    /// What `store(on:…)` did.
    struct SaveResult: Sendable {
        let stored: PresetBody
        let playing: PresetBody
        let replaced: URL
        /// Where the pedal is now, if it moved to the slot saved to.
        let nowAt: PresetLocation?
    }

    /// Stores the sound playing now at `destination`, keeping what it replaces. Saved somewhere
    /// other than its own slot, the pedal then plays the new copy (as SAVE on the pedal does), so
    /// the next save goes there too instead of overwriting the original.
    nonisolated private static func store(on pod: POD, at destination: PresetLocation, home: PresetLocation?,
                                          keepingPreviousIn keep: URL) throws -> SaveResult {
        let body = try pod.readEditBuffer()  // the pedal's own copy, including anything not mirrored
        let replaced = try pod.store(body, at: destination, keepingPreviousIn: keep)
        guard destination != home else { return SaveResult(stored: body, playing: body, replaced: replaced, nowAt: nil) }
        try pod.select(destination)
        Thread.sleep(forTimeInterval: 0.5) // the pedal loads the preset and announces it
        return SaveResult(stored: body, playing: try pod.readEditBuffer(), replaced: replaced,
                          nowAt: (try? pod.currentLocation()) ?? destination)
    }

    /// After saving elsewhere: the copy is now the sound playing. It's the same sound, so the undo
    /// history (cleared when the pedal announced the switch) still applies.
    private func follow(_ saved: SaveResult, to destination: PresetLocation, history: UndoHistory) {
        guard let now = saved.nowAt else { return }
        location = now
        pendingSetlist = nil
        self.history = history
        if selection != .live { selection = .live }
    }

    /// Throws away unsaved edits: puts the stored version of the current slot back on the pedal.
    func revert() {
        guard canEdit, let location else { return }
        recordUndo(live.map(LiveValue.body), name: "Revert Changes")
        write("Reverted to the saved “\(stored[location]?.name ?? location.bankName)”") { [weak self] pod in
            let saved = try pod.readPreset(at: location)
            try pod.loadIntoEditBuffer(saved)
            Self.onMain { self?.stored[location] = saved }
            return saved
        }
    }

    /// The preset `offset` steps from the one playing, wrapping within its setlist (as the pedal's
    /// up and down switches do).
    func neighbour(_ offset: Int) -> PresetLocation? {
        guard let location else { return nil }
        let count = PresetLocation.presetsPerSet
        return PresetLocation(set: location.set, preset: ((location.preset + offset) % count + count) % count)
    }

    /// A preset file waiting for the player to agree to replace unsaved edits.
    var pendingAudition: URL?

    /// Plays a saved 4096-byte preset (a replaced version, a backup, a probe dump) in place of the
    /// sound playing now, asking first if that would discard unsaved edits. Nothing is stored.
    func requestAudition(_ url: URL) {
        if mayLoseChanges { pendingAudition = url } else { audition(url) }
    }

    func audition(_ url: URL) {
        pendingAudition = nil
        guard canEditLive || (pod != nil && !isWriting) else { return }
        let body: PresetBody
        do {
            body = try PresetBody(bytes: Array(Data(contentsOf: url)))
        } catch {
            errorMessage = "Couldn't open \(url.lastPathComponent): it isn't a saved POD HD500X preset (4096 bytes)."
            return
        }
        selection = .live
        pendingKnobs = [:]
        recordUndo(live.map(LiveValue.body), name: "Open \(url.deletingPathExtension().lastPathComponent)")
        write("Playing “\(body.name)” from \(url.lastPathComponent). Save it (⌘S or ⇧⌘S) to keep it.") { pod in
            try pod.loadIntoEditBuffer(body)
            return try pod.readEditBuffer()
        }
    }

    /// Switches to a stored preset, asking first if that would discard unsaved edits.
    func requestPlay(_ destination: PresetLocation) {
        if mayLoseChanges {
            if savedCopyMissing, let location { read(location) }
            pendingPlay = destination
        } else {
            play(destination)
        }
    }

    /// Switches the pedal to a stored preset and shows it live.
    func play(_ destination: PresetLocation) {
        guard let pod, !isWriting else { return }
        isWriting = true
        clearUndo()
        pendingKnobs = [:] // edits to the sound being left; sent after the switch they'd land on the new one
        selection = .live
        worker.async { [weak self] in
            let result = Result { try pod.select(destination) }
            Self.onMain {
                guard let self else { return }
                self.isWriting = false
                if case .failure(let error) = result { self.errorMessage = "Couldn't switch presets: \(error)" }
            }
        }
    }

    /// Runs a write on the worker after any knob values still on their way, then shows the result.
    private func write(_ message: String?, completion: ((Result<PresetBody, Error>) -> Void)? = nil,
                       _ work: @escaping @Sendable (POD) throws -> PresetBody) {
        guard let pod, !isWriting else {
            completion?(.failure(AgentRefusal(pod == nil ? notConnectedText : "The editor is busy. Try again in a moment.")))
            return
        }
        isWriting = true
        // Queue knob values that haven't been sent yet ahead of the write (the worker runs in order).
        if !pendingKnobs.isEmpty { sendPendingKnobs() }
        worker.async { [weak self] in
            let result = Result { try work(pod) }
            Self.onMain {
                guard let self else { return }
                self.isWriting = false
                switch result {
                case .success(let body):
                    self.setLive(body)
                    if let message { self.logText(message) }
                case .failure(let error):
                    self.errorMessage = "\(error)".prefix(1).uppercased() + "\(error)".dropFirst()
                    self.reloadLive()
                }
                completion?(result)
            }
        }
    }

    // MARK: Copy and paste

    static let presetPasteboardType = NSPasteboard.PasteboardType("local.hd500x-editor.preset")
    /// The pasteboard's change count after the app last copied a preset, and that preset's name.
    private(set) var copied: (changeCount: Int, name: String)?

    /// The preset a sidebar selection stands for: the sound playing now (unsaved edits and all),
    /// or a stored preset.
    func preset(for selection: PresetSelection?) -> PresetBody? {
        switch selection {
        case .live?: live
        case .stored(let location)?: stored[location]
        case nil: nil
        }
    }

    /// "Paste “Lead Solo”" while the app's own copy is still on the clipboard.
    var pasteTitle: String {
        if let copied, copied.changeCount == NSPasteboard.general.changeCount { return "Paste “\(copied.name)”" }
        return "Paste Preset"
    }

    func copyPreset(_ selection: PresetSelection? = nil) {
        let selection = selection ?? self.selection
        guard let body = preset(for: selection) else { return }
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setData(Data(body.bytes), forType: Self.presetPasteboardType)
        pasteboard.setString(body.name, forType: .string)
        copied = (pasteboard.changeCount, body.name)
        logText("Copied “\(body.name)”\(Self.place(of: selection))")
    }

    private static func place(of selection: PresetSelection?) -> String {
        switch selection {
        case .live?: " (the sound playing now)"
        case .stored(let location)?: " (\(location.shortDescription))"
        case nil: ""
        }
    }

    /// The preset on the clipboard: one copied here, or a 4096-byte preset file copied in Finder.
    static var clipboardPreset: PresetBody? {
        let pasteboard = NSPasteboard.general
        if let data = pasteboard.data(forType: presetPasteboardType), let body = try? PresetBody(bytes: Array(data)) {
            return body
        }
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        for url in urls {
            if let data = try? Data(contentsOf: url), let body = try? PresetBody(bytes: Array(data)) { return body }
        }
        return nil
    }

    /// Pastes the clipboard's preset onto a sidebar selection (see `paste(_:into:)`).
    func pastePreset(into selection: PresetSelection? = nil) {
        guard let target = selection ?? self.selection else { return }
        guard let body = Self.clipboardPreset else {
            errorMessage = "There's no preset on the clipboard. Copy one first (a preset in the list, Now Playing, or a saved .bin file in Finder)."
            return
        }
        paste(body, into: target)
    }

    /// Pastes a preset:
    /// - onto Now Playing, it replaces the sound playing now, unsaved, like opening a preset file;
    /// - onto a stored preset, it's stored there (the replaced preset is kept in Replaced). Pasted
    ///   onto the preset playing, the pedal also plays the pasted sound.
    /// Either way it's one undo step.
    func paste(_ body: PresetBody, into target: PresetSelection,
               completion: ((Result<PresetBody, Error>) -> Void)? = nil) {
        guard canEditLive else {
            completion?(.failure(AgentRefusal(pod == nil ? notConnectedText : "The editor is busy. Try again in a moment.")))
            return
        }
        switch target {
        case .live:
            pendingKnobs = [:]
            recordUndo(live.map(LiveValue.body), name: "Paste “\(body.name)”")
            write("Pasted “\(body.name)” into the sound playing now. Save to keep it.", completion: completion) { pod in
                try pod.loadIntoEditBuffer(body)
                return try pod.readEditBuffer()
            }
        case .stored(let destination):
            let keep = Self.replacedDirectory
            let playing = location == destination ? live : nil
            if playing != nil { pendingKnobs = [:] }
            write(nil, completion: completion) { [weak self] pod in
                let replacedFile = try pod.store(body, at: destination, keepingPreviousIn: keep)
                let replaced = try PresetBody(bytes: Array(Data(contentsOf: replacedFile)))
                if playing != nil { try pod.loadIntoEditBuffer(body) }
                let now = try pod.readEditBuffer()
                Self.onMain {
                    guard let self else { return }
                    self.beginUndoGroup("Paste “\(body.name)”")
                    self.recordUndo(.slot(destination, replaced), name: "Paste")
                    if let playing { self.recordUndo(.body(playing), name: "Paste") }
                    self.endUndoGroup()
                    self.stored[destination] = body
                    self.logText("Pasted “\(body.name)” into \(destination.shortDescription), replacing “\(replaced.name)” "
                                 + "(kept in Documents › HD500X Editor › Replaced › \(replacedFile.lastPathComponent))")
                }
                return now
            }
        }
    }

    /// Undo and redo of a paste into a slot: stores the other version back, reading it back to check.
    func storeForUndo(_ body: PresetBody, at location: PresetLocation) {
        guard let pod else { return }
        stored[location] = body
        worker.async { [weak self] in
            do {
                try pod.storeVerified(body, at: location)
            } catch {
                Self.onMain {
                    self?.stored[location] = nil
                    self?.errorMessage = "Couldn't put “\(body.name)” back in \(location.shortDescription): \(error)"
                }
            }
        }
    }

    func agentCopy(from source: PresetSelection, to destination: PresetLocation) async throws -> (copied: PresetBody, replaced: PresetBody?) {
        _ = try liveForAgent()
        let body: PresetBody
        switch source {
        case .live: body = try await agentRefreshLive()
        case .stored(let location): body = try await perform { try $0.readPreset(at: location) }
        }
        let replaced = try await perform { try $0.readPreset(at: destination) }
        _ = try await withCheckedThrowingContinuation { continuation in
            paste(body, into: .stored(destination)) { continuation.resume(with: $0) }
        }
        return (body, replaced)
    }

    // MARK: Backup

    func backUp() {
        guard let pod, backupProgress == nil, !isRestoringBackup else { return }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let directory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("HD500X Editor/Backups/\(stamp)", isDirectory: true)
        backupProgress = 0
        logText("Backup started. You can keep editing while it runs.")
        worker.async { [weak self] in
            let session = Result { try BackupSession(pod: pod, directory: directory) }
            Self.onMain {
                switch session {
                case .success(let session): self?.continueBackup(session)
                case .failure(let error): self?.finishBackup(.failure(error))
                }
            }
        }
    }

    /// One preset per job on the worker, so knob turns and other edits get through in between.
    private func continueBackup(_ session: BackupSession) {
        worker.async { [weak self] in
            guard let progress = session.step() else {
                let result = Result { try session.finish() }
                Self.onMain { self?.finishBackup(result) }
                return
            }
            Self.onMain {
                guard let self else { return }
                self.stored[progress.location] = progress.preset
                self.backupProgress = Double(progress.done) / Double(progress.total)
                self.continueBackup(session)
            }
        }
    }

    private func finishBackup(_ result: Result<BackupResult, Error>) {
        backupProgress = nil
        switch result {
        case .success(let backup):
            finishedBackup = backup
            refreshRecentBackups()
            logText(backup.error.map { "Backup stopped after \(backup.presetCount) presets: \($0)" }
                    ?? "Backup saved: \(backup.presetCount) presets")
        case .failure(let error):
            errorMessage = "Backup failed: \(error)"
        }
    }

    // MARK: Restore

    static let backupsDirectory = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("HD500X Editor/Backups", isDirectory: true)

    struct RestoreStatus: Equatable {
        let text: String
        let fraction: Double
    }

    /// A backup chosen to restore: the Restore Backup sheet shows while it's set.
    var restoreCandidate: SavedBackup?
    /// What a restore is doing while it runs. Editing waits until it's done.
    private(set) var restoreStatus: RestoreStatus?
    var isRestoringBackup: Bool { restoreStatus != nil }
    /// A restore started from the window that has finished: the app shows what it did.
    var finishedRestore: RestoreResult?
    private var restoreCompletion: ((Result<RestoreResult, Error>) -> Void)?

    /// The backups in Documents › HD500X Editor › Backups, newest first, for Pedal › Restore Backup.
    private(set) var recentBackups: [SavedBackup.Summary] = []

    func refreshRecentBackups() {
        let folder = Self.backupsDirectory
        DispatchQueue.global(qos: .utility).async { [weak self] in
            let found = SavedBackup.Summary.all(in: folder)
            Self.onMain { self?.recentBackups = found }
        }
    }

    /// "12 Dec 2026 at 17:38 · 512 presets", and what a backup was taken before.
    static func menuTitle(of backup: SavedBackup.Summary) -> String {
        var title = backup.created?.formatted(date: .abbreviated, time: .shortened) ?? backup.directory.lastPathComponent
        title += backup.presetCount == BackupSession.total ? " · all presets"
            : " · setlist\(backup.setlists.count == 1 ? "" : "s") \(backup.setlists.map { "\($0 + 1)" }.joined(separator: ", "))"
        if backup.note?.hasPrefix("The pedal before restoring") == true { title += " (before a restore)" }
        return title
    }

    func chooseBackupToRestore(_ directory: URL) {
        do {
            restoreCandidate = try SavedBackup(directory: directory)
        } catch {
            errorMessage = "Couldn't read that backup: \(error)"
        }
    }

    /// Why a restore can't start now, or nil.
    var restoreRefusal: String? {
        if pod == nil { return notConnectedText }
        if isRestoringBackup { return "A restore is already running." }
        if backupProgress != nil { return "A backup is running. Restore when it's done." }
        if isWriting { return "The editor is busy saving or switching presets. Try again in a moment." }
        return nil
    }

    /// Puts `setlists` (0-based) of `backup` back on the pedal (see `RestoreSession`): the pedal's
    /// own presets there are saved to Backups first, then only presets that differ are written.
    @discardableResult
    func restore(_ backup: SavedBackup, setlists: [Int],
                 completion: ((Result<RestoreResult, Error>) -> Void)? = nil) -> Bool {
        restoreCandidate = nil
        guard restoreRefusal == nil, let pod, !setlists.isEmpty else { return false }
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let previous = Self.backupsDirectory.appendingPathComponent("\(stamp) before restore", isDirectory: true)
        restoreStatus = RestoreStatus(text: "Checking", fraction: 0)
        restoreCompletion = completion
        if !pendingKnobs.isEmpty { sendPendingKnobs() }
        logText("Restoring \(backup.directory.lastPathComponent): saving the pedal's presets first")
        worker.async { [weak self] in
            let session = Result {
                try RestoreSession(pod: pod, backup: backup, setlists: setlists, previousDirectory: previous)
            }
            Self.onMain {
                switch session {
                case .success(let session): self?.continueRestore(session)
                case .failure(let error): self?.finishRestore(.failure(error))
                }
            }
        }
        return true
    }

    /// One step per job on the worker, so the pedal's own pushes are handled in between.
    private func continueRestore(_ session: RestoreSession) {
        worker.async { [weak self] in
            guard let step = session.step() else {
                let result = session.finish()
                Self.onMain { self?.finishRestore(.success(result)) }
                return
            }
            Self.onMain {
                guard let self else { return }
                if let location = step.location, let preset = step.preset { self.stored[location] = preset }
                let verb = switch step.phase {
                case .checking: "Checking"
                case .writing: "Restoring"
                case .renaming: "Renaming"
                }
                self.restoreStatus = RestoreStatus(text: "\(verb) \(step.done)/\(step.total)",
                                                   fraction: Double(step.done) / Double(max(step.total, 1)))
                self.continueRestore(session)
            }
        }
    }

    private func finishRestore(_ result: Result<RestoreResult, Error>) {
        restoreStatus = nil
        refreshRecentBackups()
        let completion = restoreCompletion
        restoreCompletion = nil
        switch result {
        case .success(let restore):
            for rename in restore.renamed { setlistNames[rename.set] = rename.name }
            logText(Self.summary(of: restore))
            if completion == nil { finishedRestore = restore }
        case .failure(let error):
            if completion == nil { errorMessage = "Couldn't restore the backup: \(error)" }
        }
        completion?(result)
    }

    /// "Wrote 12 presets and renamed 1 setlist; the other 500 already matched."
    static func summary(of restore: RestoreResult) -> String {
        let written = restore.written.count, renamed = restore.renamed.count
        var parts = ["wrote \(written) preset\(written == 1 ? "" : "s")"]
        if renamed > 0 { parts.append("renamed \(renamed) setlist\(renamed == 1 ? "" : "s")") }
        var text = parts.joined(separator: " and ")
        if let error = restore.error {
            return "Restore stopped (\(error)). It " + text + " before stopping."
        }
        let same = restore.checked - written
        text = text.prefix(1).uppercased() + text.dropFirst()
        return text + (same > 0 ? "; the other \(same) already matched." : ".")
    }

    // MARK: Pushed events

    private func handle(_ event: PODEvent) {
        log(event)
        switch event {
        case .setlistSelected(let set):
            pendingSetlist = set
        case .presetChangeStarted:
            isChangingPreset = true
        case .presetSelected(let preset):
            isChangingPreset = true
            clearUndo() // another preset (or the same one reloaded): the edits are gone
            location = PresetLocation(set: pendingSetlist ?? location?.set ?? 0, preset: preset)
            pendingSetlist = nil
        case .presetLoaded(let body):
            isChangingPreset = false
            clearUndo()
            live = body
            if let location { stored[location] = body }
        case let .expressionPedal(pedal, position):
            expression[pedal] = position
        case .presetSettingChanged(let id, _, _):
            // Cab settings are mirrored; others (mixer, inputs) aren't decoded: read them once a burst settles.
            if var body = live, body.apply(event) == .applied {
                if body.bytes != live?.bytes { recordPedalEdit(event, from: live) }
                live = body
                if let cab = CabSetting.from(settingID: id) { touch(cab.slot) }
            } else {
                scheduleLiveReload()
            }
        case .presetSavedOnPedal:
            if let location { stored[location] = nil; read(location) }
        default:
            if let slot = event.slot {
                touch(slot)
                // Turning a knob on the pedal brings that block into the inspector.
                if case .parameterChanged = event, isShowingLive { selectedBlock = slot }
            }
            guard var body = live else { return }
            switch body.apply(event) {
            case .applied:
                if body.bytes != live?.bytes { recordPedalEdit(event, from: live) }
                live = body
            case .needsReload:
                recordPedalEdit(event, from: live)
                scheduleLiveReload()
            case .notApplicable: break
            }
        }
    }

    /// A knob turned or switch pressed on the pedal is an edit like any other: ⌘Z undoes it.
    /// Called only when the event changes the sound, so echoes of the editor's own writes aren't steps.
    private func recordPedalEdit(_ event: PODEvent, from body: PresetBody?) {
        guard !isChangingPreset, let body, let before = LiveValue.replaced(by: event, in: body) else { return }
        switch before {
        case let .parameter(slot, id, field, _):
            recordUndo(before, name: field == .value ? parameterLabel(slot, id)
                                                     : "\(parameterLabel(slot, id)) \(field == .heel ? "Heel" : "Toe")",
                       key: LiveValue.knobKey(slot, id, field))
        case let .controller(slot, id, _): recordUndo(before, name: "\(parameterLabel(slot, id)) Pedal")
        case let .active(slot, on): recordUndo(before, name: "\(slot) \(on ? "Off" : "On")")
        case let .footswitch(slot, _): recordUndo(before, name: "\(slot) Footswitch")
        case let .cab(slot, setting, _): recordUndo(before, name: catalog.name(of: setting), key: "\(slot) \(setting)")
        case .tempo: recordUndo(before, name: "Tempo", key: Self.tempoKey)
        case .body:
            if case let .parameterChanged(_, slot?, _, id, _) = event {
                recordUndo(before, name: parameterLabel(slot, id), key: LiveValue.knobKey(slot, id))
            } else {
                recordUndo(before, name: "\(event.slot.map { "\($0) " } ?? "")Model")
            }
        case .name, .slot: break
        }
    }

    fileprivate func touch(_ slot: BlockSlot) {
        let generation = (touchGeneration[slot] ?? 0) + 1
        touchGeneration[slot] = generation
        recentlyTouched.insert(slot)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
            MainActor.assumeIsolated {
                guard let self, self.touchGeneration[slot] == generation else { return }
                self.recentlyTouched.remove(slot)
            }
        }
    }

    private func log(_ event: PODEvent) {
        let key: String?
        switch event {
        case .expressionPedal(let pedal, _): key = "exp-\(pedal)"
        case let .parameterChanged(field, _, item, id, _): key = "param-\(item)-\(id)-\(field)"
        case .presetSettingChanged(let id, _, _): key = "setting-\(id)"
        default: key = nil
        }
        append(LoggedEvent(time: Date(), text: describe(event), key: key))
    }

    /// Event text with model and parameter names, e.g. "Amp A · DRIVE 63%".
    private func describe(_ event: PODEvent) -> String {
        func model(_ slot: BlockSlot) -> UInt32? { live?.blocks.first { $0.slot == slot }?.modelType }
        switch event {
        case let .parameterChanged(field, slot?, _, id, value):
            let name = model(slot).flatMap { catalog.parameterName(id, model: $0) } ?? String(format: "parameter 0x%08X", id)
            let what = field == .value ? name : "\(name) \(field.rawValue)"
            let parameter = Parameter(id: id, rawValue: value.bitPattern, heel: 0, toe: 0, controller: 0)
            let shown = model(slot).map { catalog.valueText(of: parameter, model: $0) }
                ?? (parameter.isInteger ? "\(parameter.intValue)" : String(format: "%.0f%%", value * 100))
            return "\(slot) · \(what) \(shown)"
        case let .presetSettingChanged(id, isFloat, raw):
            guard let (setting, slot) = CabSetting.from(settingID: id), isFloat != setting.isMic else { return event.description }
            let value = setting.isMic ? catalog.micName(Int(raw)) : setting.scale.text(Float(bitPattern: raw))
            return "\(slot) · \(catalog.name(of: setting)) \(value)"
        case let .bypassChanged(slot?, _, on):
            let name = model(slot).flatMap { catalog.name(ofModel: $0) }.map { " (\($0))" } ?? ""
            return "\(slot)\(name) \(on ? "on" : "off")"
        case let .modelChanged(slot?, _, type):
            return "\(slot) → \(catalog.name(ofModel: type) ?? String(format: "model 0x%08X", type))"
        case let .footswitchChanged(slot?, _, footswitch):
            return "\(slot) · footswitch \(footswitch == 0 ? "none" : footswitch == 9 ? "EXP toe" : "FS\(footswitch)")"
        default:
            return event.description
        }
    }

    func logText(_ text: String) {
        append(LoggedEvent(time: Date(), text: text, key: nil))
    }

    private func append(_ entry: LoggedEvent) {
        if let key = entry.key, events.last?.key == key {
            events[events.count - 1] = entry
        } else {
            events.append(entry)
        }
        if events.count > 300 { events.removeFirst(events.count - 300) }
    }

    nonisolated fileprivate static func onMain(_ work: @escaping @MainActor () -> Void) {
        DispatchQueue.main.async { MainActor.assumeIsolated(work) }
    }
}

// MARK: - AI agents

/// A problem an agent's request ran into, worded for the agent.
struct AgentRefusal: Error, CustomStringConvertible {
    let description: String
    init(_ description: String) { self.description = description }
}

/// What AI agents can do, through the same mirror, queue and safeguards as the window. Each call
/// finishes once the pedal has the change, so the agent can read the result straight away.
extension PedalStore {
    /// Runs `work` on the pedal after everything already queued (knob values included).
    func perform<T: Sendable>(_ work: @escaping @Sendable (POD) throws -> T) async throws -> T {
        guard let pod else { throw AgentRefusal(notConnectedText) }
        if !pendingKnobs.isEmpty { sendPendingKnobs() }
        return try await withCheckedThrowingContinuation { continuation in
            worker.async { continuation.resume(with: Result { try work(pod) }) }
        }
    }

    var notConnectedText: String {
        switch connection {
        case .busy: return "The pedal is in use by another app (POD HD500X Edit?). Quit that app and try again."
        case .failed(let reason): return "HD500X Editor can't reach the pedal: \(reason)"
        default: return "The pedal isn't connected. Plug it in over USB and switch it on."
        }
    }

    /// The live sound, ready to edit. Brings the window to it so the player sees what changes.
    func liveForAgent() throws -> PresetBody {
        guard let live, pod != nil else { throw AgentRefusal(notConnectedText) }
        guard !isWriting else { throw AgentRefusal("The editor is busy saving or switching presets. Try again in a moment.") }
        if selection != .live { selection = .live }
        return live
    }

    /// The sound playing now, for an agent that only looks: the window stays where the player left it.
    func liveForAgentToRead() throws -> PresetBody {
        guard let live, pod != nil else { throw AgentRefusal(notConnectedText) }
        return live
    }

    func agentLog(_ text: String) { logText("AI · " + text) }

    /// Waits (up to a few seconds) while the app is still making its first connection.
    func agentWaitForConnection() async {
        let deadline = Date().addingTimeInterval(8)
        while connection == .connecting || isConnecting, Date() < deadline {
            try? await Task.sleep(for: .milliseconds(200))
        }
    }

    func agentShow(_ slot: BlockSlot) {
        selectedBlock = slot
        touch(slot)
    }

    /// Reads the edit buffer from the pedal and mirrors it.
    @discardableResult
    func agentRefreshLive() async throws -> PresetBody {
        let body = try await perform { try $0.readEditBuffer() }
        setLive(body)
        return body
    }

    func agentSetModel(_ slot: BlockSlot, _ type: UInt32) async throws -> PresetBody {
        _ = try liveForAgent()
        recordUndo(live.map(LiveValue.body), name: "\(slot) Model")
        agentLog("\(slot) → \(catalog.name(ofModel: type) ?? String(format: "model 0x%08X", type))")
        agentShow(slot)
        let body = try await perform { pod -> PresetBody in
            try pod.setModel(slot, modelType: type)
            Thread.sleep(forTimeInterval: 0.4) // the pedal loads the model's defaults
            return try pod.readEditBuffer()
        }
        setLive(body)
        return body
    }

    func agentSetInteger(_ slot: BlockSlot, id: UInt32, value: Int32) {
        guard let pod else { return }
        // Turning TEMPO SYNC on moves the TIME or SPEED knob too (see below): keep the whole sound.
        recordUndo(ParameterID.isSyncNote(id) ? live.map(LiveValue.body)
                                              : currentValue(.parameter(slot, id: id, field: .value, raw: 0)),
                   name: parameterLabel(slot, id), key: LiveValue.knobKey(slot, id))
        live?.setParameter(slot, id: id, rawValue: UInt32(bitPattern: value))
        worker.async { [weak self] in
            do { try pod.setParameter(slot, id: id, intValue: value) } catch {
                Self.onMain { self?.errorMessage = "Couldn't change the pedal: \(error)" }
            }
        }
        // Turning TEMPO SYNC on makes the pedal move the TIME or SPEED knob (and its heel and toe)
        // to the note's time, without saying so: read the sound again to show where it went.
        if ParameterID.isSyncNote(id), value != 0 { scheduleLiveReload() }
    }

    /// Waits until everything queued so far has reached the pedal.
    func agentFlush() async throws {
        try await perform { _ in }
    }

    private func agentWrite<T: Sendable>(_ work: @escaping @Sendable (POD) throws -> T) async throws -> T {
        _ = try liveForAgent()
        isWriting = true
        defer { isWriting = false }
        return try await perform(work)
    }

    func agentRename(_ name: String) async throws -> PresetBody {
        recordUndo(live.map { .name($0.name) }, name: "Rename")
        let body = try await agentWrite { pod -> PresetBody in
            var body = try pod.readEditBuffer()
            body.setName(name)
            try pod.loadIntoEditBuffer(body)
            return body
        }
        setLive(body)
        agentLog("Renamed to “\(body.name)”")
        return body
    }

    func agentSetTempo(_ bpm: Float) async throws -> PresetBody {
        _ = try liveForAgent()
        setTempo(bpm)
        try await agentFlush()
        return try await agentRefreshLive()
    }

    func agentRenameSetlist(_ set: Int, to name: String) async throws -> String {
        let old = setlistTitle(set)
        let stored = try await agentWrite { pod in try pod.renameSet(set, to: name) }
        setlistNames[set] = stored
        agentLog("Renamed setlist \(set + 1) from “\(old)” to “\(stored)”")
        return stored
    }

    /// Stores the sound playing now; returns the stored copy and where the replaced preset was kept.
    func agentSave(to destination: PresetLocation) async throws -> (PresetBody, URL) {
        let keep = Self.replacedDirectory
        let home = location
        let history = self.history
        let saved = try await agentWrite { pod in
            try Self.store(on: pod, at: destination, home: home, keepingPreviousIn: keep)
        }
        stored[destination] = saved.stored
        follow(saved, to: destination, history: history)
        setLive(saved.playing)
        agentLog("Saved “\(saved.stored.name)” to \(destination.shortDescription). The version it replaced is in Documents › HD500X Editor › Replaced › \(saved.replaced.lastPathComponent)")
        return (saved.stored, saved.replaced)
    }

    func agentRevert() async throws -> PresetBody {
        guard let location else { throw AgentRefusal("The pedal didn't say which slot is playing, so there's nothing to revert to.") }
        recordUndo(live.map(LiveValue.body), name: "Revert Changes")
        let saved = try await agentWrite { pod -> PresetBody in
            let saved = try pod.readPreset(at: location)
            try pod.loadIntoEditBuffer(saved)
            return saved
        }
        stored[location] = saved
        setLive(saved)
        agentLog("Reverted to the saved “\(saved.name)”")
        return saved
    }

    func agentSelect(_ destination: PresetLocation) async throws -> PresetBody {
        clearUndo()
        let (body, now) = try await agentWrite { pod -> (PresetBody, PresetLocation?) in
            try pod.select(destination)
            Thread.sleep(forTimeInterval: 0.5) // the pedal loads the preset and announces it
            return (try pod.readEditBuffer(), try pod.currentLocation())
        }
        location = now ?? destination
        stored[location!] = body
        setLive(body)
        agentLog("Switched to \(destination.shortDescription), “\(body.name)”")
        return body
    }

    func agentStored(_ location: PresetLocation) async throws -> PresetBody {
        if let body = stored[location] { return body }
        let body = try await perform { try $0.readPreset(at: location) }
        stored[location] = body
        return body
    }

    /// Every preset in a setlist, reading the ones not seen yet.
    func agentSetlist(_ set: Int) async throws -> [PresetBody] {
        let locations = (0..<PresetLocation.presetsPerSet).compactMap { PresetLocation(set: set, preset: $0) }
        let missing = locations.filter { stored[$0] == nil }
        if !missing.isEmpty {
            let bodies = try await perform { pod in try missing.map { try pod.readPreset(at: $0) } }
            for (location, body) in zip(missing, bodies) { stored[location] = body }
        }
        return try locations.map { location in
            guard let body = stored[location] else { throw AgentRefusal("Couldn't read \(location).") }
            return body
        }
    }
}

extension PODEvent {
    /// The block an event is about, if any.
    var slot: BlockSlot? {
        switch self {
        case let .parameterChanged(_, slot, _, _, _): return slot
        case let .bypassChanged(slot, _, _): return slot
        case let .modelChanged(slot, _, _): return slot
        case let .controllerChanged(slot, _, _, _): return slot
        case let .footswitchChanged(slot, _, _): return slot
        default: return nil
        }
    }
}
