import Foundation
import HD500XAgent
import HD500XKit
import Observation

/// Runs the MCP tools against the app's store, on the main actor.
final class PedalAgent: MCPToolProvider, Sendable {
    let store: PedalStore

    init(store: PedalStore) { self.store = store }

    var tools: [MCPTool] { ToneTools.definitions }

    func call(_ name: String, arguments: [String: JSON]) async -> MCPToolResult {
        await run(name, arguments)
    }

    @MainActor
    private func run(_ name: String, _ arguments: [String: JSON]) async -> MCPToolResult {
        do {
            return .json(try await dispatch(name, arguments))
        } catch let failure as ToolFailure {
            return .error(failure.description)
        } catch let refusal as AgentRefusal {
            return .error(refusal.description)
        } catch {
            return .error("The pedal reported a problem: \(error)")
        }
    }

    @MainActor
    private var describer: ToneDescriber { ToneDescriber(catalog: store.catalog) }

    @MainActor
    private func dispatch(_ name: String, _ arguments: [String: JSON]) async throws -> JSON {
        // An agent can start the app; give it a moment to reach the pedal before answering.
        if name != "list_models" { await store.agentWaitForConnection() }
        switch name {
        case "get_status": return status()
        case "get_tone": return try await tone(location: PresetLocation.parse(arguments["location"]))
        case "list_presets": return try await presets(setlist: arguments["setlist"])
        case "list_models":
            return try describer.listModels(kind: arguments["kind"]?.stringValue, search: arguments["search"]?.stringValue,
                                            includeParameters: arguments["include_parameters"]?.boolValue ?? false)
        case "set_model":
            return try await asOneStep("AI Model Change") { try await setModel(arguments) }
        case "set_parameters":
            return try await asOneStep("AI Change") { try await setParameters(arguments["changes"]) }
        case "switch_blocks":
            return try await asOneStep("AI Switching") { try await switchBlocks(arguments["changes"]) }
        case "rename_tone":
            return try await asOneStep("AI Rename") { try await rename(arguments["name"]) }
        case "set_tempo": return try await asOneStep("AI Tempo") { try await setTempo(arguments["bpm"]) }
        case "list_backups": return listBackups()
        case "restore_backup": return try await restoreBackup(arguments)
        case "rename_setlist": return try await renameSetlist(arguments)
        case "undo": return try await undo(redo: arguments["redo"]?.boolValue == true)
        case "copy_preset": return try await copyPreset(arguments)
        case "save_tone": return try await save(PresetLocation.parse(arguments["location"]))
        case "revert_tone": return try await revert()
        case "select_preset": return try await select(arguments)
        default: throw ToolFailure("Unknown tool \(name).")
        }
    }

    /// One tool call is one step in the editor's undo history, however much it changed.
    @MainActor
    private func asOneStep(_ name: String, _ work: () async throws -> JSON) async throws -> JSON {
        store.beginUndoGroup(name)
        defer { store.endUndoGroup() }
        return try await work()
    }

    @MainActor
    private func undo(redo: Bool) async throws -> JSON {
        _ = try store.liveForAgent()
        guard let name = redo ? store.redo(fromAgent: true) : store.undo(fromAgent: true) else {
            throw ToolFailure(redo ? "There's nothing to redo." : "There's nothing to undo since the preset was loaded.")
        }
        try await store.agentFlush()
        try await Task.sleep(for: .milliseconds(300)) // a whole-sound restore reads the result back
        let body = try await store.agentRefreshLive()
        var extra = playing()
        extra["source"] = "playing now"
        extra[redo ? "redid" : "undid"] = .string(name)
        if let next = store.undoName { extra["nextUndo"] = .string(next) }
        return describer.describe(body, extra: extra)
    }

    // MARK: Reading

    @MainActor
    private func playing() -> [String: JSON] {
        var out: [String: JSON] = [:]
        if let location = store.location {
            out["location"] = .string(location.agentText)
            out["setlist"] = .string(store.setlistTitle(location.set))
        }
        if let live = store.live {
            out["name"] = .string(live.name)
            out["unsavedChanges"] = store.savedCopyMissing ? "unknown (the saved copy hasn't been read)" : .bool(store.hasUnsavedChanges)
        }
        return out
    }

    @MainActor
    private func status() -> JSON {
        var out: [String: JSON] = [
            "connected": .bool(store.connection.isConnected),
            "modelNames": .string(store.catalog.source.description),
        ]
        switch store.connection {
        case .connected(let model): out["pedal"] = .string(model)
        default: out["problem"] = .string(store.notConnectedText)
        }
        if store.connection.isConnected { out["playing"] = .object(playing()) }
        if store.isWriting { out["busy"] = "saving or switching presets" }
        return .object(out)
    }

    @MainActor
    private func tone(location: PresetLocation?) async throws -> JSON {
        if let location {
            let body = try await store.agentStored(location)
            return describer.describe(body, extra: [
                "source": "stored preset",
                "location": .string(location.agentText),
                "setlist": .string(store.setlistTitle(location.set)),
                "playingNow": .bool(location == store.location),
            ])
        }
        let live = try store.liveForAgentToRead()
        var extra = playing()
        extra["source"] = "playing now"
        return describer.describe(live, extra: extra)
    }

    @MainActor
    private func presets(setlist: JSON?) async throws -> JSON {
        guard let setlist, !setlist.isNull else {
            _ = try store.liveForAgentToRead()
            return [
                "setlists": .array((0..<PresetLocation.setCount).map {
                    ["setlist": .number(Double($0 + 1)), "name": .string(store.setlistTitle($0))]
                }),
                "playing": .object(playing()),
            ]
        }
        guard let number = setlist.numberValue, number == number.rounded(), (1...8).contains(number) else {
            throw ToolFailure("setlist is a number from 1 to 8.")
        }
        let set = Int(number) - 1
        let bodies = try await store.agentSetlist(set)
        return [
            "setlist": .number(number),
            "name": .string(store.setlistTitle(set)),
            "presets": .array(bodies.enumerated().map { index, body in
                ["location": .string(PresetLocation(set: set, preset: index)!.agentText), "name": .string(body.name)]
            }),
        ]
    }

    // MARK: Editing

    @MainActor
    private func block(_ slot: BlockSlot, in body: PresetBody) -> Block {
        body.blocks.first { $0.slot == slot }!
    }

    @MainActor
    private func setModel(_ arguments: [String: JSON]) async throws -> JSON {
        let slot = try BlockSlot.parse(arguments["block"])
        guard let wanted = arguments["model"]?.stringValue else { throw ToolFailure("Give the model to put in \(slot).") }
        let before = block(slot, in: try store.liveForAgent())
        let type = try describer.resolveModel(wanted, for: slot)
        let body = try await store.agentSetModel(slot, type)
        let after = block(slot, in: body)
        var out = describer.describe(after, in: body).objectValue ?? [:]
        out["previousModel"] = .string(before.isEmpty ? "None" : describer.modelName(before.modelType))
        if after.modelType != type {
            out["warning"] = .string("The pedal kept \(describer.modelName(after.modelType)) instead of \(describer.modelName(type)).")
        } else if !after.isEmpty {
            out["note"] = "The knobs are at this model's defaults."
        }
        return .object(out)
    }

    @MainActor
    private func setParameters(_ changes: JSON?) async throws -> JSON {
        guard let list = changes?.arrayValue, !list.isEmpty else { throw ToolFailure("Give at least one change: {block, parameter, value}.") }
        let live = try store.liveForAgent()
        struct Planned {
            let slot: BlockSlot; let parameter: Parameter; let name: String
            let value: ParameterValue?; let pedal: PedalSetting
        }
        struct PlannedCab { let slot: BlockSlot; let setting: CabSetting; let value: Float }
        var cabChanges: [PlannedCab] = []
        // Check every change before sending any, so a typo doesn't leave half a change on the pedal.
        let planned: [Planned] = try list.compactMap { change in
            let slot = try BlockSlot.parse(change["block"])
            let block = block(slot, in: live)
            guard !block.isEmpty else { throw ToolFailure("\(slot) is empty. Put a model in it with set_model first.") }
            guard let wanted = change["parameter"]?.stringValue else { throw ToolFailure("Each change needs a parameter name.") }
            if slot.cabPath != nil {
                guard block.modelType & 0xFFFF != 0xFFFF else { throw ToolFailure("\(slot) is set to No Cab, which has no settings.") }
                guard change["pedal"] == nil, change["heel"] == nil, change["toe"] == nil else {
                    throw ToolFailure("Cab settings can't follow an expression pedal.")
                }
                let setting = try describer.resolveCabSetting(wanted)
                cabChanges.append(PlannedCab(slot: slot, setting: setting, value: try describer.cabValue(change["value"], for: setting)))
                return nil
            }
            let parameter = try describer.resolveParameter(wanted, in: block)
            let name = describer.parameterName(parameter, in: block)
            let display = describer.catalog.display(of: parameter.id, model: block.modelType)
            let pedal = try PedalSetting.parse(pedal: change["pedal"], heel: change["heel"], toe: change["toe"],
                                               for: parameter, name: name, scale: display?.scale ?? .percent)
            let value = try change["value"].map { try ParameterValue.parse($0, for: parameter, name: name, display: display) }
            guard value != nil || !pedal.isEmpty else {
                throw ToolFailure("\(name): give a value, or pedal with heel and toe.")
            }
            return Planned(slot: slot, parameter: parameter, name: name, value: value, pedal: pedal)
        }
        var results: [JSON] = []
        var resynced: [BlockSlot] = []
        for change in cabChanges {
            let name = describer.catalog.name(of: change.setting)
            var entry: [String: JSON] = ["block": .string(change.slot.description), "parameter": .string(name)]
            if let from = live.cabSetting(change.setting, change.slot) {
                entry["from"] = describer.describe(change.setting, value: from)["value"]
            }
            entry["to"] = describer.describe(change.setting, value: change.value)["value"]
            store.setCabSetting(change.slot, change.setting, value: change.value)
            if !change.setting.isMic { store.agentLog("\(change.slot) · \(name) \(change.setting.scale.text(change.value))") }
            results.append(.object(entry))
        }
        for change in planned {
            let block = block(change.slot, in: live)
            var entry: [String: JSON] = ["block": .string(change.slot.description), "parameter": .string(change.name)]
            let pedal = change.pedal
            if let controller = pedal.controller, controller != change.parameter.controller {
                store.setController(change.slot, id: change.parameter.id, controller: controller)
            }
            if let heel = pedal.heel { store.setPedalPosition(change.slot, id: change.parameter.id, field: .heel, value: heel) }
            if let toe = pedal.toe { store.setPedalPosition(change.slot, id: change.parameter.id, field: .toe, value: toe) }
            if !pedal.isEmpty {
                let controller = pedal.controller ?? change.parameter.controller
                entry["pedal"] = .string(controller == 0 ? "none" : "EXP \(controller)")
                if controller != 0 {
                    entry["heel"] = ToneDescriber.rounded(pedal.heel ?? change.parameter.heel)
                    entry["toe"] = ToneDescriber.rounded(pedal.toe ?? change.parameter.toe)
                }
                if pedal.heel != nil || pedal.toe != nil {
                    let scale = describer.catalog.display(of: change.parameter.id, model: block.modelType)?.scale ?? .percent
                    store.agentLog("\(change.slot) · \(change.name) heel \(scale.text(pedal.heel ?? change.parameter.heel)), toe \(scale.text(pedal.toe ?? change.parameter.toe))")
                }
            }
            switch change.value {
            case nil:
                break
            case .float(let value)?:
                store.setParameter(change.slot, id: change.parameter.id, value: value)
                let after = Parameter(id: change.parameter.id, rawValue: value.bitPattern, heel: change.parameter.heel,
                                      toe: change.parameter.toe, controller: change.parameter.controller)
                let shown = describer.catalog.valueText(of: after, model: block.modelType)
                let isChoice = describer.catalog.display(of: change.parameter.id, model: block.modelType)?.choiceList != nil
                entry["from"] = describer.describe(change.parameter, in: block)["value"]
                if isChoice {
                    entry["to"] = .string(shown)
                } else {
                    entry["to"] = ToneDescriber.rounded(value)
                    if let display = describer.describe(after, in: block)["display"] { entry["display"] = display }
                }
                store.agentLog("\(change.slot) · \(change.name) \(shown)")
            case .int(let value)?:
                store.agentSetInteger(change.slot, id: change.parameter.id, value: value)
                let after = Parameter(id: change.parameter.id, rawValue: UInt32(bitPattern: value), heel: 0, toe: 0, controller: 0)
                let shown = describer.catalog.valueText(of: after, model: block.modelType)
                entry["from"] = describer.describe(change.parameter, in: block)["value"]
                entry["to"] = describer.catalog.display(of: change.parameter.id, model: block.modelType)?.choiceList != nil
                    ? .string(shown) : .number(Double(value))
                if ParameterID.isSyncNote(change.parameter.id), value != 0 {
                    resynced.append(change.slot)
                    entry["note"] = "The pedal moves the synced TIME/SPEED knob (and its heel and toe) to this note's time; turning sync off later leaves it there."
                }
                store.agentLog("\(change.slot) · \(change.name) \(shown)")
            }
            if change.value != nil, (pedal.controller ?? change.parameter.controller) != 0 {
                entry["note"] = .string("An expression pedal controls this knob, so moving the pedal will override this value. Set heel and toe instead.")
            }
            results.append(.object(entry))
        }
        if let last = planned.last?.slot ?? cabChanges.last?.slot { store.agentShow(last) }
        try await store.agentFlush()
        guard !resynced.isEmpty else { return ["changed": .array(results)] }
        // The pedal moved the synced knobs without reporting it: read them back.
        try await Task.sleep(for: .milliseconds(300))
        let body = try await store.agentRefreshLive()
        let moved: [JSON] = body.blocks.filter { resynced.contains($0.slot) }.flatMap { block in
            block.parameters.compactMap { p -> JSON? in
                guard let note = describer.catalog.syncedNote(of: p.id, in: block) else { return nil }
                return ["block": .string(block.slot.description), "parameter": .string(describer.parameterName(p, in: block)),
                        "value": ToneDescriber.rounded(p.value), "display": .string(describer.catalog.valueText(of: p, model: block.modelType)),
                        "syncedTo": .string(note)]
            }
        }
        return ["changed": .array(results), "syncedKnobs": .array(moved)]
    }

    @MainActor
    private func switchBlocks(_ changes: JSON?) async throws -> JSON {
        guard let list = changes?.arrayValue, !list.isEmpty else {
            throw ToolFailure("Give at least one change: {block, on} or {block, footswitch}.")
        }
        _ = try store.liveForAgent()
        // The pedal's own state, not the mirror: "on" for a block that's already on switches it off.
        let live = try await store.agentRefreshLive()
        let planned: [(slot: BlockSlot, on: Bool?, footswitch: UInt8?)] = try list.map { change in
            let slot = try BlockSlot.parse(change["block"])
            guard !block(slot, in: live).isEmpty else { throw ToolFailure("\(slot) is empty, so there's nothing to switch.") }
            let on = try change["on"].map { json -> Bool in
                guard let on = json.boolValue else { throw ToolFailure("on is true or false.") }
                return on
            }
            let footswitch = try change["footswitch"].map { try Footswitch.parse($0) }
            if footswitch != nil, slot.cabPath != nil {
                throw ToolFailure("\(slot) switches with its amp, so it has no footswitch of its own.")
            }
            guard on != nil || footswitch != nil else { throw ToolFailure("Each change needs on, footswitch, or both.") }
            return (slot, on, footswitch)
        }
        var wantedOn: [BlockSlot: Bool] = [:], wantedSwitch: [BlockSlot: UInt8] = [:]
        for change in planned { // the last word for each block counts
            if let on = change.on { wantedOn[change.slot] = on }
            if let fs = change.footswitch { wantedSwitch[change.slot] = fs }
        }
        let switches = BlockSlot.bodyOrder.compactMap { slot in
            wantedSwitch[slot].flatMap { fs in block(slot, in: live).footswitch == fs ? nil : (slot, fs) }
        }
        for (slot, fs) in switches {
            store.setFootswitch(slot, fs)
            store.agentLog("\(slot) · footswitch \(Footswitch.name(fs))")
        }
        let changes = BlockSlot.bodyOrder.compactMap { slot in
            wantedOn[slot].flatMap { on in block(slot, in: live).isActive == on ? nil : (slot, on) }
        }
        for (slot, on) in changes {
            store.setActive(slot, on)
            store.agentLog("\(slot) \(on ? "on" : "off")")
        }
        if let last = changes.last?.0 ?? switches.last?.0 ?? planned.last?.slot { store.agentShow(last) }
        if !changes.isEmpty || !switches.isEmpty {
            try await store.agentFlush()
            try await Task.sleep(for: .milliseconds(250)) // an amp takes its cab with it; let that land
        }
        let body = changes.isEmpty && switches.isEmpty ? live : try await store.agentRefreshLive()
        return ["blocks": .array(body.blocks.filter { !$0.isEmpty }.map {
            ["block": .string($0.slot.description), "model": .string(describer.modelName($0.modelType)), "on": .bool($0.isActive),
             "footswitch": .string(Footswitch.name($0.footswitch))]
        })]
    }

    @MainActor
    private func rename(_ name: JSON?) async throws -> JSON {
        let name = PresetBody.storableName(name?.stringValue ?? "")
        guard !name.isEmpty else { throw ToolFailure("Give a name of 1–16 plain ASCII characters.") }
        let body = try await store.agentRename(name)
        return ["name": .string(body.name), "note": "Save the tone to keep the name."]
    }

    @MainActor
    private func setTempo(_ value: JSON?) async throws -> JSON {
        guard let bpm = value?.numberValue, (Double(Tempo.range.lowerBound)...Double(Tempo.range.upperBound)).contains(bpm) else {
            throw ToolFailure("bpm is a number from 30 to 240.")
        }
        let was = try store.liveForAgent().tempo
        let body = try await store.agentSetTempo(Float(bpm))
        store.agentLog("Tempo \(Tempo.text(was)) → \(Tempo.text(body.tempo)) BPM")
        return ["tempoBPM": .number((Double(body.tempo) * 10).rounded() / 10), "was": .number((Double(was) * 10).rounded() / 10),
                "note": "Save the tone to keep the tempo."]
    }

    @MainActor
    private func copyPreset(_ arguments: [String: JSON]) async throws -> JSON {
        let source: PresetSelection
        if arguments["from"]?.stringValue?.lowercased() == "playing" {
            source = .live
        } else if let from = try PresetLocation.parse(arguments["from"]) {
            source = .stored(from)
        } else {
            throw ToolFailure("Give from: \"playing\" or a location like \"1:5D\".")
        }
        guard let to = try PresetLocation.parse(arguments["to"]) else { throw ToolFailure("Give to: a location like \"8:16D\".") }
        if case .stored(let from) = source, from == to { throw ToolFailure("from and to are the same slot.") }
        let result = try await store.agentCopy(from: source, to: to)
        store.agentLog("Copied “\(result.copied.name)” to \(to.agentText)")
        var reply: [String: JSON] = ["copied": .string(result.copied.name), "to": .string(to.agentText)]
        if let replaced = result.replaced { reply["replaced"] = .string(replaced.name) }
        reply["note"] = "The replaced preset is in Documents › HD500X Editor › Replaced; undo puts it back."
        return .object(reply)
    }

    @MainActor
    private func listBackups() -> JSON {
        let backups = SavedBackup.Summary.all(in: PedalStore.backupsDirectory)
        return ["folder": .string(PedalStore.backupsDirectory.path), "backups": .array(backups.map { backup in
            var item: [String: JSON] = [
                "backup": .string(backup.directory.lastPathComponent),
                "presets": .number(Double(backup.presetCount)),
                "setlists": .array(backup.setlists.map { set in
                    let name = set < backup.setlistNames.count ? backup.setlistNames[set] : ""
                    return ["setlist": .number(Double(set + 1)), "name": .string(name)]
                }),
            ]
            if let created = backup.created { item["created"] = .string(ISO8601DateFormatter().string(from: created)) }
            if let note = backup.note { item["note"] = .string(note) }
            return .object(item)
        })]
    }

    @MainActor
    private func restoreBackup(_ arguments: [String: JSON]) async throws -> JSON {
        guard let name = arguments["backup"]?.stringValue, !name.isEmpty else { throw ToolFailure("Give the backup: a name from list_backups.") }
        let directory = name.hasPrefix("/") ? URL(fileURLWithPath: name, isDirectory: true)
                                            : PedalStore.backupsDirectory.appendingPathComponent(name, isDirectory: true)
        let backup: SavedBackup
        do { backup = try SavedBackup(directory: directory) } catch { throw ToolFailure("Couldn't read that backup: \(error)") }
        var setlists = backup.setlists
        if let list = arguments["setlists"]?.arrayValue {
            let wanted = try list.map { json -> Int in
                guard let number = json.numberValue, (1...8).contains(Int(number)) else { throw ToolFailure("setlists are numbers 1–8.") }
                return Int(number) - 1
            }
            let missing = wanted.filter { !backup.setlists.contains($0) }
            guard missing.isEmpty else {
                throw ToolFailure("The backup has no presets in setlist \(missing.map { "\($0 + 1)" }.joined(separator: ", ")).")
            }
            setlists = wanted
        }
        if let refusal = store.restoreRefusal { throw ToolFailure(refusal) }
        if store.hasUnsavedChanges, let playing = store.location, setlists.contains(playing.set) {
            throw ToolFailure("“\(store.live?.name ?? "The preset playing")” has unsaved changes and setlist \(playing.set + 1) is being "
                              + "restored. Ask the player to save or revert first, or leave that setlist out.")
        }
        store.agentLog("Restoring \(backup.directory.lastPathComponent)")
        let result: RestoreResult = try await withCheckedThrowingContinuation { continuation in
            let started = store.restore(backup, setlists: setlists) { continuation.resume(with: $0) }
            if !started { continuation.resume(throwing: ToolFailure(store.restoreRefusal ?? "The restore couldn't start.")) }
        }
        var reply: [String: JSON] = [
            "summary": .string(PedalStore.summary(of: result)),
            "setlists": .array(result.setlists.map { .number(Double($0 + 1)) }),
            "checked": .number(Double(result.checked)),
            "written": .array(result.written.map { .string("\($0.set + 1):\($0.bankName)") }),
            "renamed": .array(result.renamed.map { ["setlist": .number(Double($0.set + 1)), "name": .string($0.name)] }),
            "previous": .string(result.previous.lastPathComponent),
        ]
        if let error = result.error { reply["error"] = .string(error) }
        return .object(reply)
    }

    @MainActor
    private func renameSetlist(_ arguments: [String: JSON]) async throws -> JSON {
        guard let number = arguments["setlist"]?.numberValue, number == number.rounded(), (1...8).contains(number) else {
            throw ToolFailure("setlist is a number from 1 to 8.")
        }
        let name = SetlistName.storable(arguments["name"]?.stringValue ?? "")
        guard !name.isEmpty else { throw ToolFailure("Give a name of 1–16 plain ASCII characters.") }
        let set = Int(number) - 1
        let was = store.setlistTitle(set)
        let stored = try await store.agentRenameSetlist(set, to: name)
        return ["setlist": .number(number), "name": .string(stored), "was": .string(was)]
    }

    @MainActor
    private func save(_ location: PresetLocation?) async throws -> JSON {
        guard let destination = location ?? store.location else {
            throw ToolFailure("The pedal didn't say which slot is playing. Give a location to save to.")
        }
        let replacedName = store.stored[destination]?.name
        let (body, replaced) = try await store.agentSave(to: destination)
        var out: [String: JSON] = [
            "saved": .string(body.name),
            "location": .string(destination.agentText),
            "setlist": .string(store.setlistTitle(destination.set)),
            "replacedVersionKeptAt": .string(replaced.path),
        ]
        if let replacedName { out["replaced"] = .string(replacedName) }
        if let now = store.location { out["playingNow"] = .string(now.agentText) }
        return .object(out)
    }

    @MainActor
    private func revert() async throws -> JSON {
        let body = try await store.agentRevert()
        var extra = playing()
        extra["source"] = "playing now"
        extra["reverted"] = true
        return describer.describe(body, extra: extra)
    }

    @MainActor
    private func select(_ arguments: [String: JSON]) async throws -> JSON {
        guard let destination = try PresetLocation.parse(arguments["location"]) else {
            throw ToolFailure("Give the preset to switch to, e.g. \"1:5D\".")
        }
        _ = try store.liveForAgent()
        if store.mayLoseChanges, arguments["discard_unsaved_changes"]?.boolValue != true {
            let what = store.hasUnsavedChanges ? "has unsaved changes" : "may have unsaved changes (its saved copy couldn't be read)"
            throw ToolFailure("“\(store.live?.name ?? "The sound playing now")” \(what), which switching would lose. Ask the player whether to save them (save_tone), throw them away (revert_tone), or switch anyway (discard_unsaved_changes: true).")
        }
        let body = try await store.agentSelect(destination)
        var extra = playing()
        extra["source"] = "playing now"
        return describer.describe(body, extra: extra)
    }
}

/// Listens for AI agents while the app runs. Agents connect through `hd500x-mcp`, which relays an
/// MCP client's stdio to the socket in Application Support.
@MainActor @Observable
final class AgentService {
    private(set) var isListening = false
    private(set) var clientCount = 0
    private(set) var problem: String?
    /// The setup sheet is open.
    var isShowingSetup = false

    var isEnabled: Bool {
        get { !UserDefaults.standard.bool(forKey: Self.disabledKey) }
        set {
            UserDefaults.standard.set(!newValue, forKey: Self.disabledKey)
            newValue ? start() : stop()
        }
    }

    @ObservationIgnored private var server: LocalSocketServer?
    @ObservationIgnored private let store: PedalStore
    private static let disabledKey = "agentsDisabled"

    init(store: PedalStore) {
        self.store = store
        if isEnabled { start() }
    }

    /// The command-line relay inside the app bundle, for MCP client settings.
    var bridgePath: String {
        Bundle.main.bundleURL.appendingPathComponent("Contents/MacOS/hd500x-mcp").path
    }

    var bridgeExists: Bool { FileManager.default.isExecutableFile(atPath: bridgePath) }

    func start() {
        guard server == nil else { return }
        let mcp = MCPServer(info: ToneTools.serverInfo, provider: PedalAgent(store: store))
        let server = LocalSocketServer(path: AgentEndpoint.socketPath) { line in await mcp.handle(line: line) }
        server.onClientCountChange = { [weak self] count in
            DispatchQueue.main.async { MainActor.assumeIsolated { self?.clientCount = count } }
        }
        do {
            try server.start()
            self.server = server
            isListening = true
            problem = nil
        } catch {
            problem = "\(error)"
            isListening = false
        }
    }

    func stop() {
        server?.stop()
        server = nil
        isListening = false
        clientCount = 0
    }
}
