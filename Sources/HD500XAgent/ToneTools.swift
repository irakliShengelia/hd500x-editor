import Foundation
import HD500XKit

/// The tools HD500X Editor offers AI agents, and the parsing and descriptions they share.
/// The app supplies the part that talks to the pedal (see `PedalAgent` in the app).
public enum ToneTools {
    /// The app's version (from its Info.plist, set from the VERSION file); "dev" outside the app.
    public static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "dev"

    public static let instructions = """
    Controls a Line 6 POD HD500X guitar multi-effects pedal through the HD500X Editor app on this Mac.

    How the pedal works:
    - A tone (preset) has 12 blocks: Amp A, Amp B, Cab A, Cab B and FX 1–8. Each holds one model \
    (an amp, a cab, or an effect) or is empty. Amp A/Cab A form path A; Amp B/Cab B form path B, used \
    for dual-amp tones.
    - The pedal plays one tone at a time. set_model, set_parameters, switch_blocks, set_tempo and rename_tone change \
    that sound immediately, so the player hears each change, but nothing is stored until save_tone.
    - Stored tones live in 8 setlists × 64 slots, written "SETLIST:BANK", e.g. "1:5D" (banks 1A–16D).

    Working well:
    - Start with get_tone to see the current sound, and list_models to find models by type or name.
    - Knob values are the pedal's own positions from 0 to 1 (0.5 is noon). get_tone also gives each \
    knob's reading in real units ("display": "350 ms") with its range. set_parameters takes either a \
    position (0.35) or a reading with its unit as a string ("350 ms", "-3 dB", "2.5 kHz", "40% L"). \
    Settings with a few choices (waveforms, on/off, KEY, SCALE, SHIFT…) list them; give the choice's name.
    - Delays and modulations with TEMPO SYNC follow the tone's tempo (tempoBPM in get_tone; change it with \
    set_tempo): set TEMPO SYNC to a note value \
    ("1/8", "Dotted 1/8", "1/4 triplet") or "Off". While it's on, the TIME or SPEED knob is marked \
    "syncedTo" and its own value isn't heard. Turning sync on moves that knob to the note's time at \
    the current tempo, and turning it off leaves it there, so note the old value first if you may \
    want it back. Stereo Delay has SYNC LEFT and SYNC RIGHT.
    - set_model resets that block's knobs to the new model's defaults; read them back with get_tone. \
    Empty FX blocks can be filled, but blocks can't be emptied yet: switch them off instead.
    - Turning an amp off also turns off its cab.
    - Make several changes in one set_parameters call, then let the player listen. If they don't like it, \
    undo takes back your whole last call (the editor's ⌘Z history is shared with the player).
    - save_tone replaces a stored preset (the replaced version is kept in Documents › HD500X Editor › \
    Replaced). Saved to another slot, the pedal then plays that new copy, as the pedal's own SAVE does. \
    Only save, revert, or switch presets when the player asks; ask which slot if unsure.
    - Cab blocks have a MIC (one of 8, by name) and E.R., LOW CUT, RES LEVEL, THUMP and DECAY (0–1); \
    set them with set_parameters like knobs. A new cab model brings its own defaults.
    - switch_blocks also assigns footswitches (FS1–FS8 or the EXP toe switch); several blocks can share one.
    - Not possible yet: moving blocks or changing the routing and the mixer.
    """

    public static let serverInfo = MCPServerInfo(name: "hd500x-editor", title: "HD500X Editor",
                                                 version: version, instructions: instructions)

    static let blockNames: [JSON] = BlockSlot.bodyOrder.map { .string($0.description) }

    static let locationProperty: JSON = [
        "type": "string",
        "description": "A stored preset as \"SETLIST:BANK\", e.g. \"1:5D\" (setlist 1–8, bank 1A–16D).",
        "pattern": "^[1-8]:([1-9]|1[0-6])[A-Da-d]$",
    ]

    static func object(_ properties: [String: JSON], required: [String] = []) -> JSON {
        ["type": "object", "properties": .object(properties), "required": .array(required.map(JSON.string)),
         "additionalProperties": false]
    }

    static func hints(readOnly: Bool, destructive: Bool = false, idempotent: Bool = true) -> JSON {
        ["readOnlyHint": .bool(readOnly), "destructiveHint": .bool(destructive),
         "idempotentHint": .bool(idempotent), "openWorldHint": false]
    }

    public static let definitions: [MCPTool] = [
        MCPTool(name: "get_status", title: "Pedal status",
                description: "Whether the pedal is connected, which preset slot is playing, its name, and whether it has unsaved changes.",
                inputSchema: object([:]), annotations: hints(readOnly: true)),
        MCPTool(name: "get_tone", title: "Read a tone",
                description: "Describes a tone: every block's model, on/off state and knob values, and the signal chain. Reads the sound playing now unless a stored preset's location is given.",
                inputSchema: object(["location": locationProperty]), annotations: hints(readOnly: true)),
        MCPTool(name: "list_presets", title: "List presets",
                description: "Without a setlist: the 8 setlist names and the slot playing now. With a setlist: the names of its 64 presets (reading them from the pedal takes a few seconds the first time).",
                inputSchema: object(["setlist": ["type": "integer", "minimum": 1, "maximum": 8, "description": "Setlist number, 1–8."]]),
                annotations: hints(readOnly: true)),
        MCPTool(name: "list_models", title: "List models",
                description: "Lists the amp, cab and effect models the pedal has, with the block types that can hold them. Filter by kind and by text in the name; include_parameters adds each model's knob names.",
                inputSchema: object([
                    "kind": ["type": "string", "enum": .array(ModelKindFilter.allCases.map { .string($0.rawValue) }),
                             "description": "Only models of this kind. \"amp\" includes preamps."],
                    "search": ["type": "string", "description": "Only models whose name contains this text (case-insensitive)."],
                    "include_parameters": ["type": "boolean", "description": "Also list each model's knob names."],
                ]),
                annotations: hints(readOnly: true)),
        MCPTool(name: "set_model", title: "Change a block's model",
                description: "Puts a model in a block of the sound playing now: an amp in Amp A/B, a cab in Cab A/B, an effect in FX 1–8 (empty FX blocks can be filled). The block's knobs reset to the model's defaults; the result lists them. Blocks can't be emptied yet: switch one off instead.",
                inputSchema: object([
                    "block": ["type": "string", "enum": .array(blockNames)],
                    "model": ["type": "string", "description": "Model name as list_models gives it (or a unique part of it), or its id like \"0x02040003\"."],
                ], required: ["block", "model"]),
                annotations: hints(readOnly: false)),
        MCPTool(name: "set_parameters", title: "Turn knobs",
                description: "Sets knobs in the sound playing now. Knobs take a position 0–1 (0.5 is noon) or a reading with its unit as a string (\"350 ms\", \"-3 dB\", \"2.5 kHz\", \"40% L\"); settings with choices take the choice's name. A knob can also follow an expression pedal: give pedal \"EXP 1\" or \"EXP 2\" with heel and toe (0–1, where the knob sits with the pedal back and forward), or pedal \"none\" to stop. Cab blocks take MIC (a mic name as get_tone lists it, or 0–7) and E.R., LOW CUT, RES LEVEL, THUMP, DECAY (0–1).",
                inputSchema: object([
                    "changes": [
                        "type": "array", "minItems": 1,
                        "items": object([
                            "block": ["type": "string", "enum": .array(blockNames)],
                            "parameter": ["type": "string", "description": "Knob name as get_tone shows it, e.g. \"DRIVE\", or its id like \"0x3F100003\"."],
                            "value": ["type": ["number", "boolean", "string"], "description": "0–1 for knobs, or a reading with its unit (\"350 ms\"); a choice's name for settings with choices; a mic name for a cab's MIC."],
                            "pedal": ["type": "string", "enum": ["none", "EXP 1", "EXP 2"], "description": "Which expression pedal the knob follows."],
                            "heel": ["type": "number", "minimum": 0, "maximum": 1, "description": "Knob position with the pedal back (heel down)."],
                            "toe": ["type": "number", "minimum": 0, "maximum": 1, "description": "Knob position with the pedal forward (toe down)."],
                        ], required: ["block", "parameter"]),
                    ],
                ], required: ["changes"]),
                annotations: hints(readOnly: false)),
        MCPTool(name: "switch_blocks", title: "Switch blocks and assign footswitches",
                description: "Turns blocks of the sound playing now on or off, and picks the footswitch that toggles each one. "
                    + "Turning an amp off also turns off its cab; cabs follow their amp's footswitch.",
                inputSchema: object([
                    "changes": [
                        "type": "array", "minItems": 1,
                        "items": object([
                            "block": ["type": "string", "enum": .array(blockNames)],
                            "on": ["type": "boolean"],
                            "footswitch": ["type": "string",
                                           "description": "FS1 to FS8, \"EXP toe\" (the expression pedal's toe switch) or \"none\"."],
                        ], required: ["block"]),
                    ],
                ], required: ["changes"]),
                annotations: hints(readOnly: false)),
        MCPTool(name: "rename_tone", title: "Rename the tone",
                description: "Renames the sound playing now (up to 16 plain ASCII characters). Save to keep the name.",
                inputSchema: object(["name": ["type": "string", "minLength": 1, "maxLength": 16]], required: ["name"]),
                annotations: hints(readOnly: false)),
        MCPTool(name: "set_tempo", title: "Set the tempo",
                description: "Sets the tempo of the sound playing now (30–240 BPM), as the pedal's TAP switch does. Delays and "
                    + "modulations with TEMPO SYNC follow it. It's part of the tone like a knob: save to keep it, undo takes it back.",
                inputSchema: object(["bpm": ["type": "number", "minimum": 30, "maximum": 240]], required: ["bpm"]),
                annotations: hints(readOnly: false)),
        MCPTool(name: "list_backups", title: "List backups",
                description: "Lists the backups in Documents › HD500X Editor › Backups, newest first: folder name, when it was "
                    + "taken, its setlist names and how many presets it holds. Backups made before a restore say so in note.",
                inputSchema: object([:]),
                annotations: hints(readOnly: true)),
        MCPTool(name: "restore_backup", title: "Restore a backup",
                description: "Puts a backup back on the pedal, replacing stored presets and setlist names. Only when the player "
                    + "asks. The pedal's presets in those setlists are saved to Backups first (returned as previous: restore "
                    + "that to undo), then only presets that differ are written and read back. Takes about 4 s a setlist. "
                    + "Refused while the preset playing has unsaved changes in a setlist being restored.",
                inputSchema: object([
                    "backup": ["type": "string", "description": "A folder name from list_backups, or a full path to a backup folder."],
                    "setlists": ["type": "array", "items": ["type": "integer", "minimum": 1, "maximum": 8],
                                 "description": "Setlists to restore, 1–8. Default: every setlist in the backup."],
                ], required: ["backup"]),
                annotations: hints(readOnly: false, destructive: true, idempotent: true)),
        MCPTool(name: "rename_setlist", title: "Rename a setlist",
                description: "Renames one of the 8 setlists (up to 16 plain ASCII characters). The pedal keeps setlist names "
                    + "at once: there's nothing to save, and undo doesn't take it back (rename it again). Only rename when the player asks.",
                inputSchema: object([
                    "setlist": ["type": "integer", "minimum": 1, "maximum": 8],
                    "name": ["type": "string", "minLength": 1, "maxLength": 16],
                ], required: ["setlist", "name"]),
                annotations: hints(readOnly: false)),
        MCPTool(name: "save_tone", title: "Save the tone",
                description: "Stores the sound playing now in its own slot, or in another slot if a location is given, replacing what's there. The replaced preset is kept in Documents › HD500X Editor › Replaced. Only save when the player asks.",
                inputSchema: object(["location": locationProperty]),
                annotations: hints(readOnly: false, destructive: true)),
        MCPTool(name: "copy_preset", title: "Copy a preset",
                description: "Copies a stored preset, or the sound playing now (\"playing\", unsaved edits included), into another "
                    + "slot, replacing what's there. The replaced preset is kept in Documents › HD500X Editor › Replaced, and undo "
                    + "puts it back. Copied onto the slot playing, the pedal plays the copy. Only when the player asks.",
                inputSchema: object([
                    "from": ["type": "string", "description": "\"playing\", or a location like \"1:5D\"."],
                    "to": locationProperty,
                ], required: ["from", "to"]),
                annotations: hints(readOnly: false, destructive: true)),
        MCPTool(name: "undo", title: "Undo a change",
                description: "Undoes the last change to the sound playing now, like ⌘Z in the editor: one whole tool call of yours, "
                    + "or the player's last edit in the editor window. With redo: true, redoes what was undone. History starts "
                    + "when a preset is loaded. Returns the tone afterwards.",
                inputSchema: object([
                    "redo": ["type": "boolean", "description": "Redo instead of undo."],
                ]),
                annotations: hints(readOnly: false)),
        MCPTool(name: "revert_tone", title: "Discard changes",
                description: "Throws away unsaved changes: puts the stored version of the current slot back on the pedal.",
                inputSchema: object([:]),
                annotations: hints(readOnly: false, destructive: true)),
        MCPTool(name: "select_preset", title: "Switch presets",
                description: "Switches the pedal to a stored preset, as pressing its footswitch would. Refuses if the sound playing now has unsaved changes, unless discard_unsaved_changes is true.",
                inputSchema: object([
                    "location": locationProperty,
                    "discard_unsaved_changes": ["type": "boolean", "description": "Switch even though unsaved changes will be lost."],
                ], required: ["location"]),
                annotations: hints(readOnly: false, destructive: true)),
    ]
}

/// A problem with a tool call, worded for the agent to act on.
public struct ToolFailure: Error, Equatable, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

public enum ModelKindFilter: String, CaseIterable, Sendable {
    case amp, preamp, cab, fx
    case dynamics, distortion, modulation, delay, reverb, filter, pitch, wah, eq
    case volume = "volume/pan"
    case fxLoop = "fx loop"
}

// MARK: - Parsing arguments

extension BlockSlot {
    /// "Amp A", "ampA", "amp a", "FX 3", "fx3", "Cab B"…
    public init?(agentName text: String) {
        let t = text.lowercased().filter { !$0.isWhitespace && $0 != "_" && $0 != "-" }
        switch t {
        case "ampa": self = .ampA
        case "ampb": self = .ampB
        case "caba": self = .cabA
        case "cabb": self = .cabB
        default:
            guard t.hasPrefix("fx"), let n = Int(t.dropFirst(2)), (1...8).contains(n) else { return nil }
            self = .fx(n)
        }
    }

    public static func parse(_ value: JSON?) throws -> BlockSlot {
        guard let text = value?.stringValue else { throw ToolFailure("Give a block: Amp A, Amp B, Cab A, Cab B or FX 1–8.") }
        guard let slot = BlockSlot(agentName: text) else {
            throw ToolFailure("There's no block called \"\(text)\". Blocks are Amp A, Amp B, Cab A, Cab B and FX 1–8.")
        }
        return slot
    }

    var isAmp: Bool { self == .ampA || self == .ampB }
    var isCab: Bool { self == .cabA || self == .cabB }

    /// Whether this block can hold a model of this type.
    public func accepts(_ type: UInt32) -> Bool {
        if isAmp { return type >> 16 == 0x0007 }
        if isCab { return type >> 16 == 0x0107 }
        return type >> 24 == 0x02
    }
}

extension PresetLocation {
    /// "1:5D": the 1-based setlist and the bank as the pedal shows it.
    public var agentText: String { "\(set + 1):\(bankName)" }

    public static func parse(_ value: JSON?) throws -> PresetLocation? {
        guard let value, !value.isNull else { return nil }
        // Only the pedal's own bank names ("5D"): a bare number would be ambiguous.
        guard let text = value.stringValue, text.last?.isLetter == true,
              let location = PresetLocation(parsing: text.trimmingCharacters(in: .whitespaces)) else {
            throw ToolFailure("\"\(value.stringValue ?? value.compactText)\" isn't a preset location. Write it as SETLIST:BANK, e.g. \"1:5D\" (setlist 1–8, bank 1A–16D).")
        }
        return location
    }
}

/// How a knob follows an expression pedal, checked against what the parameter takes.
public struct PedalSetting: Equatable, Sendable {
    /// 0 none, 1 EXP 1, 2 EXP 2; nil leaves the assignment as it is.
    public var controller: UInt8?
    public var heel: Float?
    public var toe: Float?

    public var isEmpty: Bool { controller == nil && heel == nil && toe == nil }

    public init(controller: UInt8? = nil, heel: Float? = nil, toe: Float? = nil) {
        self.controller = controller
        self.heel = heel
        self.toe = toe
    }

    public static func parse(pedal: JSON?, heel: JSON?, toe: JSON?, for parameter: Parameter, name: String,
                             scale: KnobScale = .percent) throws -> PedalSetting {
        var setting = PedalSetting()
        if let pedal {
            switch pedal.stringValue?.uppercased().replacingOccurrences(of: " ", with: "") {
            case "NONE"?, "OFF"?: setting.controller = 0
            case "EXP1"?: setting.controller = 1
            case "EXP2"?: setting.controller = 2
            default: throw ToolFailure("pedal is \"none\", \"EXP 1\" or \"EXP 2\".")
            }
        }
        func position(_ json: JSON?, _ end: String) throws -> Float? {
            guard let json else { return nil }
            if let text = json.stringValue { return try ParameterValue.reading(text, scale: scale, name: "\(name) \(end)") }
            guard let number = json.numberValue, (0...1).contains(number) else {
                throw ToolFailure("\(name) \(end) takes 0 to 1\(scale.isPercent ? "" : ", or a reading from \(scale.rangeText)").")
            }
            return Float(number)
        }
        setting.heel = try position(heel, "heel")
        setting.toe = try position(toe, "toe")
        guard !setting.isEmpty else { return setting }
        if parameter.isInteger {
            throw ToolFailure("\(name) can't follow an expression pedal.")
        }
        if parameter.controller > 2 {
            throw ToolFailure("\(name) is controlled by something other than EXP 1 or 2, so it's left as it is.")
        }
        return setting
    }
}

/// The footswitch that turns a block on and off, as the pedal stores it: 0 none, 1–8 FS1–FS8, 9 EXP toe.
public enum Footswitch {
    public static func parse(_ json: JSON?) throws -> UInt8 {
        let problem = ToolFailure("A footswitch is FS1 to FS8, \"EXP toe\" or \"none\".")
        if let n = json?.numberValue {
            guard n == n.rounded(), (0...8).contains(n) else { throw problem }
            return UInt8(n)
        }
        guard let text = json?.stringValue else { throw problem }
        let t = text.lowercased().filter { !$0.isWhitespace }
        if ["none", "off", "no", "nofs"].contains(t) { return 0 }
        if t.contains("toe") { return 9 }
        let digits = t.hasPrefix("fs") ? String(t.dropFirst(2)) : t
        guard let n = UInt8(digits), (1...8).contains(n) else { throw problem }
        return n
    }

    public static func name(_ footswitch: UInt8) -> String {
        switch footswitch {
        case 0: return "none"
        case 9: return "EXP toe"
        default: return "FS\(footswitch)"
        }
    }
}

/// A value for one parameter, checked against what the parameter takes.
public enum ParameterValue: Equatable, Sendable {
    case float(Float)
    case int(Int32)

    public static func parse(_ json: JSON?, for parameter: Parameter, name: String,
                             display: ParameterDisplay? = nil) throws -> ParameterValue {
        if let list = display?.choiceList {
            if ParameterID.isSyncNote(parameter.id) {
                // Note numbers mean nothing to a caller: take a note name, or false for off.
                if json?.boolValue == false { return .int(0) }
                guard json?.stringValue != nil else {
                    throw ToolFailure("\(name) takes a note value: \(list.choices.map(\.label).joined(separator: ", ")).")
                }
            }
            return try choice(json, in: list, name: name)
        }
        let scale = display?.scale ?? .percent
        if !parameter.isInteger, let text = json?.stringValue {
            return .float(try reading(text, scale: scale, name: name))
        }
        guard let number = json?.numberValue else {
            throw ToolFailure("\(name) needs a number\(parameter.isInteger ? "" : " from 0 to 1").")
        }
        if parameter.isInteger {
            guard number == number.rounded(), let int = Int32(exactly: number) else {
                throw ToolFailure("\(name) takes whole numbers; \(JSON.format(number)) isn't one.")
            }
            if let range = ParameterID.integerRange(parameter.id), !range.contains(int) {
                throw ToolFailure("\(name) goes from \(range.lowerBound) to \(range.upperBound).")
            }
            return .int(int)
        }
        guard (0...1).contains(number) else {
            let hint: String
            if !scale.isPercent {
                hint = " Or give a reading with its unit, from \(scale.rangeText), e.g. \"\(scale.text(display: number))\"."
            } else {
                hint = (1...100).contains(number) ? " For \(JSON.format(number))%, give \(JSON.format(number / 100)) or \"\(JSON.format(number))%\"." : ""
            }
            throw ToolFailure("\(name) takes 0 to 1 (0.5 is noon).\(hint)")
        }
        return .float(Float(number))
    }

    /// A reading with its unit ("350 ms", "-3 dB", "40% L") as a 0…1 knob position.
    public static func reading(_ text: String, scale: KnobScale, name: String) throws -> Float {
        guard let reading = scale.parse(text) else {
            throw ToolFailure("\(name) takes a reading from \(scale.rangeText) (e.g. \"\(scale.text(0.5))\"), or a position 0–1; \"\(text)\" isn't one.")
        }
        let (low, high) = (min(scale.low, scale.high), max(scale.low, scale.high))
        // Allow what rounding to the shown precision can add.
        let slack = pow(10, -Double(scale.decimals)) / 2
        guard reading >= low - slack, reading <= high + slack else {
            throw ToolFailure("\(name) goes from \(scale.rangeText); \(scale.text(display: reading)) is outside that.")
        }
        return scale.value(forDisplay: reading)
    }

    /// One of a setting's choices, by name; or by number (whole numbers for KEY, SCALE, SHIFT;
    /// a 0–1 position for the others, taken to the nearest choice).
    static func choice(_ json: JSON?, in list: ChoiceList, name: String) throws -> ParameterValue {
        let names = list.choices.map(\.label).joined(separator: ", ")
        func result(_ value: Float) -> ParameterValue { list.isInteger ? .int(Int32(value)) : .float(value) }
        if let text = json?.stringValue {
            if let found = list.choice(named: text) { return result(found.value) }
            throw ToolFailure("\(name) has no choice \"\(text)\". Choices: \(names).")
        }
        if let on = json?.boolValue, list.choices.count == 2 { return result(list.choices[on ? 1 : 0].value) }
        guard let number = json?.numberValue else { throw ToolFailure("\(name) takes one of: \(names).") }
        if list.isInteger {
            guard let found = list.choices.first(where: { Double($0.value) == number }) else {
                throw ToolFailure("\(name) takes one of: \(names) (or their numbers \(JSON.format(Double(list.choices.first!.value)))–\(JSON.format(Double(list.choices.last!.value)))).")
            }
            return result(found.value)
        }
        guard (0...1).contains(number) else { throw ToolFailure("\(name) takes one of: \(names).") }
        let nearest = list.choices.min { abs(Double($0.value) - number) < abs(Double($1.value) - number) }!
        return result(nearest.value)
    }
}

// MARK: - Describing tones and models

/// Turns presets and the model catalog into the JSON the tools return.
public struct ToneDescriber: Sendable {
    public let catalog: ModelCatalog

    public init(catalog: ModelCatalog) { self.catalog = catalog }

    public func modelName(_ type: UInt32) -> String {
        if type == PresetLayout.emptyFX || type == PresetLayout.emptyAmpOrCab { return "None" }
        return catalog.name(ofModel: type) ?? String(format: "Model 0x%08X", type)
    }

    /// "Amp", "Preamp", "Cab", or the FX category.
    public func kind(ofModel type: UInt32) -> String {
        switch type >> 16 {
        case 0x0007: return catalog.name(ofModel: type)?.hasSuffix(" Pre") == true ? "Preamp" : "Amp"
        case 0x0107: return "Cab"
        default: return FXCategory(modelType: type)?.name ?? "FX"
        }
    }

    public func parameterName(_ parameter: Parameter, in block: Block) -> String {
        if let name = catalog.parameterName(parameter.id, model: block.modelType) { return name }
        return parameter.id == ParameterID.tempoSync ? "TEMPO SYNC" : parameter.shortLabel
    }

    /// A knob value to 3 decimal places (0.6000000238 → 0.6).
    public static func rounded(_ value: Float) -> JSON {
        guard value.isFinite else { return .null }
        return .number((Double(value) * 1000).rounded() / 1000)
    }

    public func describe(_ parameter: Parameter, in block: Block) -> JSON {
        var out: [String: JSON] = [
            "name": .string(parameterName(parameter, in: block)),
            "id": .string(String(format: "0x%08X", parameter.id)),
        ]
        let display = catalog.display(of: parameter.id, model: block.modelType)
        if let list = display?.choiceList {
            out["value"] = .string(list.label(of: parameter) ?? "\(parameter.intValue)")
            out["choices"] = .array(list.choices.map { .string($0.label) })
        } else if parameter.isInteger {
            out["value"] = .number(Double(parameter.intValue))
            out["integer"] = true
        } else {
            out["value"] = Self.rounded(parameter.value)
        }
        if let info = catalog.parameters(ofModel: block.modelType).first(where: { $0.id == parameter.id }), !info.isMain {
            out["secondary"] = true
        }
        if let scale = display?.scale, !scale.isPercent, !parameter.isInteger, parameter.value.isFinite {
            out["display"] = .string(scale.text(parameter.value))
            out["range"] = .string(scale.rangeText)
        }
        if let note = catalog.syncedNote(of: parameter.id, in: block) { out["syncedTo"] = .string(note) }
        if parameter.controller != 0 {
            out["controlledBy"] = .string(parameter.controller <= 2 ? "EXP \(parameter.controller)" : "controller \(parameter.controller)")
            out["heel"] = Self.rounded(parameter.heel)
            out["toe"] = Self.rounded(parameter.toe)
            if let scale = display?.scale, !scale.isPercent {
                out["heelDisplay"] = .string(scale.text(parameter.heel))
                out["toeDisplay"] = .string(scale.text(parameter.toe))
            }
        }
        return .object(out)
    }

    /// Parameters in the order the pedal shows them.
    func ordered(_ block: Block) -> [Parameter] {
        let rank = Dictionary(catalog.parameters(ofModel: block.modelType).enumerated().map { ($0.element.id, $0.offset) },
                              uniquingKeysWith: { a, _ in a })
        return catalog.allParameters(of: block).enumerated()
            .sorted { (rank[$0.element.id] ?? 100 + $0.offset) < (rank[$1.element.id] ?? 100 + $1.offset) }
            .map(\.element)
    }

    /// A block, with a cab's mic and settings when `body` is given.
    public func describe(_ block: Block, in body: PresetBody? = nil) -> JSON {
        guard !block.isEmpty else { return ["block": .string(block.slot.description), "empty": true] }
        var out: [String: JSON] = [
            "block": .string(block.slot.description),
            "kind": .string(kind(ofModel: block.modelType)),
            "model": .string(modelName(block.modelType)),
            "modelId": .string(String(format: "0x%08X", block.modelType)),
            "on": .bool(block.isActive),
            "parameters": .array(ordered(block).map { describe($0, in: block) }),
        ]
        if let body, block.slot.cabPath != nil, block.modelType & 0xFFFF != 0xFFFF {
            out["parameters"] = .array(body.cabSettings(block.slot).map { describe($0.setting, value: $0.value) })
        }
        if let lane = block.lane { out["position"] = .string(lane.description) }
        if block.footswitch != 0, block.slot.cabPath == nil { out["footswitch"] = .string(Footswitch.name(block.footswitch)) }
        return .object(out)
    }

    public func describe(_ body: PresetBody, extra: [String: JSON] = [:]) -> JSON {
        let chain = SignalChain(body)
        func names(_ blocks: [Block]) -> JSON {
            .array(blocks.map { .string("\($0.slot) (\(modelName($0.modelType)))\($0.isActive ? "" : " off")") })
        }
        var out: [String: JSON] = [
            "name": .string(body.name),
            "tempoBPM": Self.rounded(body.tempo),
            "signalChain": [
                "pre": names(chain.pre), "pathA": names(chain.pathA), "pathB": names(chain.pathB),
                "post": names(chain.post), "dualAmp": .bool(chain.isDualPath),
            ],
            "blocks": .array(body.blocks.map { describe($0, in: body) }),
        ]
        if !chain.unplaced.isEmpty { out["signalChain"] = .object(out["signalChain"]!.objectValue!.merging(["unplaced": names(chain.unplaced)]) { a, _ in a }) }
        for (key, value) in extra { out[key] = value }
        return .object(out)
    }

    /// A cab setting as agents see it: the mic by name with the choices, the rest 0–1.
    public func describe(_ setting: CabSetting, value: Float) -> JSON {
        var out: [String: JSON] = ["name": .string(catalog.name(of: setting))]
        if setting.isMic {
            out["value"] = .string(catalog.micName(Int(value)))
            out["choices"] = .array((0..<CabSetting.micCount).map { .string(catalog.micName($0)) })
        } else {
            out["value"] = Self.rounded(value)
            if !setting.scale.isPercent {
                out["display"] = .string(setting.scale.text(value))
                out["range"] = .string(setting.scale.rangeText)
            }
        }
        return .object(out)
    }

    /// Finds a cab setting by name: "MIC", "E.R." (or "ER", "early reflections"), "LOW CUT", "low_cut"…
    public func resolveCabSetting(_ text: String) throws -> CabSetting {
        func plain(_ s: String) -> String { s.uppercased().filter { $0.isLetter } }
        let wanted = plain(text)
        let aliases: [CabSetting: [String]] = [.earlyReflections: ["EARLYREFLECTIONS", "REFLECTIONS"], .resLevel: ["RES", "RESONANCE"]]
        if let found = CabSetting.allCases.first(where: { s in
            [catalog.name(of: s), s.description, s.key].map(plain).contains(wanted) || aliases[s, default: []].contains(wanted)
        }) {
            return found
        }
        let names = CabSetting.allCases.map { catalog.name(of: $0) }
        throw ToolFailure("A cab has no setting \"\(text)\". Its settings: \(names.joined(separator: ", ")).")
    }

    /// A value for a cab setting: a mic by name (or part of one) or number 0–7, otherwise 0–1.
    public func cabValue(_ json: JSON?, for setting: CabSetting) throws -> Float {
        let name = catalog.name(of: setting)
        guard setting.isMic else {
            if let text = json?.stringValue { return try ParameterValue.reading(text, scale: setting.scale, name: name) }
            guard let number = json?.numberValue, (0...1).contains(number) else {
                throw ToolFailure("\(name) takes 0 to 1\(setting.scale.isPercent ? "" : ", or a reading from \(setting.scale.rangeText)").")
            }
            return Float(number)
        }
        let mics = (0..<CabSetting.micCount).map { catalog.micName($0) }
        if let number = json?.numberValue {
            guard number == number.rounded(), (0..<Double(CabSetting.micCount)).contains(number) else {
                throw ToolFailure("\(name) is a mic name or a number from 0 to 7.")
            }
            return Float(number)
        }
        guard let text = json?.stringValue?.trimmingCharacters(in: .whitespaces).lowercased(), !text.isEmpty else {
            throw ToolFailure("\(name) takes a mic: \(mics.joined(separator: ", ")).")
        }
        if let exact = mics.firstIndex(where: { $0.lowercased() == text }) { return Float(exact) }
        let partial = mics.indices.filter { mics[$0].lowercased().contains(text) }
        if partial.count == 1 { return Float(partial[0]) }
        throw ToolFailure("\"\(text)\" \(partial.isEmpty ? "isn't one of the mics" : "matches several mics"). Mics: \(mics.joined(separator: ", ")).")
    }

    // MARK: Resolving names

    /// Finds the model a block should get, from a name, part of a name, or an id.
    public func resolveModel(_ text: String, for slot: BlockSlot) throws -> UInt32 {
        let wanted = text.trimmingCharacters(in: .whitespaces)
        let lower = wanted.lowercased()
        // Sending an "empty" model type doesn't empty a block: the pedal stores a bogus model instead.
        if ["none", "empty", "no model", "nothing", "no cab", "no amp"].contains(lower)
            || [PresetLayout.emptyFX, PresetLayout.emptyAmpOrCab, 0x0107_FFFF].contains(UInt32(lower.dropFirst(2), radix: 16) ?? 0) {
            throw ToolFailure("Blocks can't be emptied yet. Switch \(slot) off with switch_blocks instead.")
        }
        if lower.hasPrefix("0x"), let type = UInt32(lower.dropFirst(2), radix: 16) {
            guard slot.accepts(type) else { throw ToolFailure("\(slot) can't hold \(kind(ofModel: type).lowercased()) model \(wanted).") }
            // The pedal stores any id it's sent, so an unknown one leaves a bogus model behind.
            if !catalog.modelTypes.isEmpty, !catalog.modelTypes.contains(type) {
                throw ToolFailure("There's no model \(wanted). See list_models.")
            }
            return type
        }
        let fitting = catalog.modelTypes.filter { slot.accepts($0) }
        if fitting.isEmpty {
            throw ToolFailure("Model names aren't available: they're read from Line 6's POD HD500X Edit, which isn't installed. Use model ids instead.")
        }
        if let exact = fitting.first(where: { catalog.name(ofModel: $0)?.lowercased() == lower }) { return exact }
        // The exact name of a model for another block type ("Plate" for an amp) says more than a partial match would.
        if let elsewhere = catalog.modelTypes.first(where: { catalog.name(ofModel: $0)?.lowercased() == lower }) {
            throw ToolFailure("\(catalog.name(ofModel: elsewhere)!) is \(article(kind(ofModel: elsewhere))) model; \(slot) can't hold it.")
        }
        let partial = fitting.filter { catalog.name(ofModel: $0)?.lowercased().contains(lower) == true }
        if partial.count == 1 { return partial[0] }
        if partial.count > 1 {
            let names = partial.prefix(12).compactMap { catalog.name(ofModel: $0) }
            throw ToolFailure("\"\(wanted)\" matches several models: \(names.joined(separator: ", "))\(partial.count > 12 ? ", …" : ""). Give the full name.")
        }
        throw ToolFailure("There's no \(slot.isAmp ? "amp" : slot.isCab ? "cab" : "effect") model called \"\(wanted)\". See list_models.")
    }

    private func article(_ word: String) -> String {
        let lower = word.lowercased()
        return ("aeiou".contains(lower.first ?? "x") ? "an " : "a ") + lower
    }

    /// Finds a block's parameter by name ("DRIVE"), id ("0x3F100003") or fallback label ("P03").
    public func resolveParameter(_ text: String, in block: Block) throws -> Parameter {
        let wanted = text.trimmingCharacters(in: .whitespaces)
        let upper = wanted.uppercased()
        let found = catalog.allParameters(of: block).first { p in
            if upper.hasPrefix("0X"), let id = UInt32(upper.dropFirst(2), radix: 16) { return p.id == id }
            return parameterName(p, in: block).uppercased() == upper || p.shortLabel == upper
        }
        guard let found else {
            let names = ordered(block).map { parameterName($0, in: block) }
            throw ToolFailure("\(block.slot) (\(modelName(block.modelType))) has no knob \"\(wanted)\". Its knobs: \(names.joined(separator: ", ")).")
        }
        return found
    }

    // MARK: Model list

    public func listModels(kind filter: String?, search: String?, includeParameters: Bool) throws -> JSON {
        let kindFilter: ModelKindFilter?
        if let filter {
            guard let parsed = ModelKindFilter(rawValue: filter.lowercased()) else {
                throw ToolFailure("Unknown kind \"\(filter)\". Kinds: \(ModelKindFilter.allCases.map(\.rawValue).joined(separator: ", ")).")
            }
            kindFilter = parsed
        } else {
            kindFilter = nil
        }
        guard catalog.namedModelCount > 0 else {
            throw ToolFailure("Model names aren't available: they're read from Line 6's POD HD500X Edit, which isn't installed.")
        }
        let needle = search?.lowercased().trimmingCharacters(in: .whitespaces) ?? ""
        let models = catalog.modelTypes.filter { type in
            guard let name = catalog.name(ofModel: type), type & 0xFFFF != 0xFFFF else { return false }
            if !needle.isEmpty, !name.lowercased().contains(needle) { return false }
            guard let kindFilter else { return true }
            switch kindFilter {
            case .amp: return type >> 16 == 0x0007
            case .preamp: return type >> 16 == 0x0007 && name.hasSuffix(" Pre")
            case .cab: return type >> 16 == 0x0107
            case .fx: return type >> 24 == 0x02
            case .dynamics: return FXCategory(modelType: type) == .dynamics
            case .distortion: return FXCategory(modelType: type) == .distortion
            case .modulation: return FXCategory(modelType: type) == .modulation
            case .delay: return FXCategory(modelType: type) == .delay
            case .reverb: return FXCategory(modelType: type) == .reverb
            case .filter: return FXCategory(modelType: type) == .filter
            case .pitch: return FXCategory(modelType: type) == .pitch
            case .wah: return FXCategory(modelType: type) == .wah
            case .eq: return FXCategory(modelType: type) == .eq
            case .volume: return FXCategory(modelType: type) == .volumePan
            case .fxLoop: return FXCategory(modelType: type) == .fxLoop
            }
        }
        let entries: [JSON] = models.map { type in
            var entry: [String: JSON] = [
                "name": .string(catalog.name(ofModel: type) ?? ""),
                "id": .string(String(format: "0x%08X", type)),
                "kind": .string(kind(ofModel: type)),
                "blocks": .string(type >> 16 == 0x0007 ? "Amp A, Amp B" : type >> 16 == 0x0107 ? "Cab A, Cab B" : "FX 1–8"),
            ]
            if includeParameters {
                let parameters = catalog.parameters(ofModel: type)
                if !parameters.isEmpty { entry["parameters"] = .array(parameters.map { .string($0.name) }) }
            }
            return .object(entry)
        }
        return ["count": .number(Double(entries.count)), "models": .array(entries)]
    }
}
