import Foundation

/// FX category, from byte 2 of an FX model type (`0x02CC_xxxx`).
public enum FXCategory: UInt8, CaseIterable, Sendable {
    case dynamics = 0x00
    case delay = 0x02
    case modulation = 0x03
    case reverb = 0x04
    case distortion = 0x05
    case wah = 0x06
    case volumePan = 0x07
    case fxLoop = 0x08
    case pitch = 0x09
    case filter = 0x0A
    case eq = 0x0C

    public init?(modelType: UInt32) {
        guard modelType >> 24 == 0x02 else { return nil }
        self.init(rawValue: UInt8(truncatingIfNeeded: modelType >> 16))
    }

    public var name: String {
        switch self {
        case .dynamics: return "Dynamics"
        case .delay: return "Delay"
        case .modulation: return "Modulation"
        case .reverb: return "Reverb"
        case .distortion: return "Distortion"
        case .wah: return "Wah"
        case .volumePan: return "Volume/Pan"
        case .fxLoop: return "FX Loop"
        case .pitch: return "Pitch"
        case .filter: return "Filter"
        case .eq: return "Preamp/EQ"
        }
    }
}

/// One parameter of a model, in the order the pedal and Line 6's editor show them.
public struct ParameterInfo: Equatable, Sendable {
    public let id: UInt32
    public let name: String
    /// Line 6's display-format code (percent, milliseconds, semitones, …). Not decoded yet.
    public let format: UInt32?
    /// A main knob, rather than a secondary setting.
    public let isMain: Bool

    public init(id: UInt32, name: String, format: UInt32? = nil, isMain: Bool = true) {
        self.id = id
        self.name = name
        self.format = format
        self.isMain = isMain
    }
}

/// Names for model types and their parameters.
///
/// Generic names (FX categories, the amp knobs) are built in. Line 6's model names and FX parameter
/// names are read from POD HD500X Edit when it is installed (see `load()`). They are never bundled.
public struct ModelCatalog: Sendable {
    public enum Source: Equatable, Sendable, CustomStringConvertible {
        case builtIn
        case lineSixEditor(path: String, version: String)

        public var description: String {
            switch self {
            case .builtIn: return "built-in names only"
            case let .lineSixEditor(_, version): return "POD HD500X Edit \(version)"
            }
        }
    }

    public let source: Source
    let modelNames: [UInt32: String]
    let fxParameters: [UInt32: [ParameterInfo]]
    /// Labels of the six amp-panel knobs, per amp model, where they differ by model (e.g. CUT for MID).
    let ampKnobLabels: [UInt32: [String]]
    /// Preamp-only amp models ("… Pre"): no power-amp knobs (MASTER, SAG, HUM, BIAS, BIAS X).
    let preampOnly: Set<UInt32>
    /// Picture id in `pictures` for each model that has one.
    let modelPictures: [UInt32: UInt16]
    /// Line 6's equipment drawings, read from the installed editor.
    let pictures: LineSixPictures?
    /// The 8 mics in the pedal's order, with their pictures; empty without the editor.
    let mics: [(name: String, picture: UInt16?)]
    /// Line 6's names for the cab settings.
    let cabSettingNames: [CabSetting: String]
    /// Line 6's words for menu choices ("Sine", "On"…), by four-letter code.
    let menuWords: [String: String]

    init(source: Source, modelNames: [UInt32: String], fxParameters: [UInt32: [ParameterInfo]],
         ampKnobLabels: [UInt32: [String]], preampOnly: Set<UInt32>,
         modelPictures: [UInt32: UInt16] = [:], pictures: LineSixPictures? = nil,
         mics: [(name: String, picture: UInt16?)] = [], cabSettingNames: [CabSetting: String] = [:],
         menuWords: [String: String] = [:]) {
        self.source = source
        self.modelNames = modelNames
        self.fxParameters = fxParameters
        self.ampKnobLabels = ampKnobLabels
        self.preampOnly = preampOnly
        self.modelPictures = modelPictures
        self.pictures = pictures
        self.mics = mics
        self.cabSettingNames = cabSettingNames
        self.menuWords = menuWords
    }

    /// Generic names only: FX categories and amp knobs.
    public static let builtIn = ModelCatalog(source: .builtIn, modelNames: [:], fxParameters: [:],
                                             ampKnobLabels: [:], preampOnly: [])

    /// Reads names from an installed POD HD500X Edit (or POD HD500 Edit). Falls back to `builtIn`.
    /// Set `HD500X_EDITOR_APP` to the path of the editor's .app to use one elsewhere.
    public static func load() -> ModelCatalog {
        for app in LineSixEditorReader.candidateApps() {
            if let catalog = try? LineSixEditorReader.read(app: app) { return catalog }
        }
        return .builtIn
    }

    /// Number of models with a name.
    public var namedModelCount: Int { modelNames.count }

    /// Name of mic `index` (0–7): the name in Line 6's editor when it's installed, else "Mic 1"….
    public func micName(_ index: Int) -> String {
        mics.indices.contains(index) ? mics[index].name : "Mic \(index + 1)"
    }

    /// Line 6's drawing of mic `index` (PNG), if the editor is installed.
    public func micPictureData(_ index: Int) -> Data? {
        guard mics.indices.contains(index), let id = mics[index].picture else { return nil }
        return pictures?.pngData(id)
    }

    /// A cab setting's name as POD HD500X Edit shows it, or a plain one.
    public func name(of setting: CabSetting) -> String {
        cabSettingNames[setting] ?? setting.description
    }

    /// Number of models with a picture of the equipment they're based on.
    public var picturedModelCount: Int { modelPictures.count }

    /// Line 6's drawing of the amp, cab or pedal a model is based on (PNG), read from the installed
    /// POD HD500X Edit. Nil without the editor, and for models without a picture (e.g. No Cab).
    public func pictureData(ofModel type: UInt32) -> Data? {
        guard let id = modelPictures[type] else { return nil }
        return pictures?.pngData(id)
    }

    /// Every model with a name, amps first, then cabs, then FX by category.
    public var modelTypes: [UInt32] { modelNames.keys.sorted() }

    public func name(ofModel type: UInt32) -> String? {
        if type & 0xFFFF == 0xFFFF, type >> 16 == 0x0107 { return "No Cab" }
        return modelNames[type]
    }

    /// The model's parameters in display order. Empty for cabs and unknown FX.
    public func parameters(ofModel type: UInt32) -> [ParameterInfo] {
        switch type >> 16 {
        case 0x0007: return ampParameters(type)
        case 0x0107: return []
        default: return fxParameters[type] ?? []
        }
    }

    public func parameterName(_ id: UInt32, model type: UInt32) -> String? {
        parameters(ofModel: type).first { $0.id == id }?.name
    }

    // MARK: Units

    /// How a parameter reads, as POD HD500X Edit shows it: a knob in real units (ms, Hz, dB…) or a
    /// list of choices. Amp knobs, and knobs the editor gives no unit, read as 0–100 %. Nil for a
    /// whole-number parameter whose choices aren't known (without POD HD500X Edit).
    public func display(of id: UInt32, model type: UInt32) -> ParameterDisplay? {
        if type >> 24 == 0x02, let info = parameters(ofModel: type).first(where: { $0.id == id }), let format = info.format {
            if info.isMain { return .knob(Units.knob(type: format)) }
            if let list = Units.choiceList(type: format, words: menuWords) { return .choices(list) }
        }
        return id & 0xFFFF_FF00 == 0x3F00_1800 ? nil : .knob(.percent)
    }

    /// A stored value as POD HD500X Edit shows it: "350 ms", "Sine", "-3.0 dB", "63.0%".
    public func valueText(of parameter: Parameter, model type: UInt32) -> String {
        switch display(of: parameter.id, model: type) {
        case .choices(let list)?: return list.label(of: parameter) ?? "\(parameter.intValue)"
        case .knob(let scale)?: return parameter.value.isFinite ? scale.text(parameter.value) : "—"
        case nil: return "\(parameter.intValue)"
        }
    }

    /// TEMPO SYNC (and Stereo Delay's SYNC RIGHT) for models that have it, as integer parameters
    /// holding the note number. They live in the block header, not the parameter list.
    public func syncParameters(of block: Block) -> [Parameter] {
        guard !block.isEmpty else { return [] }
        let ids = Set(parameters(ofModel: block.modelType).map(\.id))
        return [(ParameterID.tempoSync, block.syncNote), (ParameterID.secondTempoSync, block.secondSyncNote)]
            .filter { ids.contains($0.0) }
            .map { Parameter(id: $0.0, rawValue: UInt32(Units.normalizedSyncNote($0.1)), heel: 0, toe: 0, controller: 0) }
    }

    /// Everything editable on a block: its stored parameters, then its tempo sync settings.
    public func allParameters(of block: Block) -> [Parameter] {
        block.parameters + syncParameters(of: block)
    }

    /// The note value a delay TIME or modulation SPEED knob follows while its block's TEMPO SYNC
    /// is on ("Dotted 1/8"); nil when it follows the knob.
    public func syncedNote(of id: UInt32, in block: Block) -> String? {
        let params = parameters(ofModel: block.modelType)
        guard display(of: id, model: block.modelType)?.scale?.followsTempo == true,
              params.contains(where: { $0.id == ParameterID.tempoSync }) else { return nil }
        // Stereo Delay has two: R TIME follows SYNC RIGHT (0x3F200030), kept in the next byte.
        let followers = params.filter { $0.isMain && Units.knob(type: $0.format ?? 0).followsTempo }.map(\.id)
        let second = params.contains { $0.id == ParameterID.secondTempoSync } && followers.firstIndex(of: id) == 1
        return Units.syncNote(second ? block.secondSyncNote : block.syncNote)
    }

    // MARK: Amps

    /// The six knobs on the pedal's amp row, left to right, and the parameter slot each one sets.
    /// Confirmed against Line 6's editor and by turning the knobs on an HD500X.
    static let ampPanelSlots: [UInt32] = [0x03, 0x00, 0x01, 0x02, 0x04, 0x05]
    static let ampPanelDefaultLabels = ["DRIVE", "BASS", "MID", "TREBLE", "PRES", "CH VOL"]

    /// Deep-editing knobs. Two amps (and their preamp-only versions) have their own set.
    static func ampDeepKnobs(_ type: UInt32) -> [(slot: UInt32, name: String)] {
        switch type {
        case 0x0007_006F: return [(0x0B, "MASTER"), (0x07, "BRIGHT")]                     // a clean amp
        case 0x0007_0070: return [(0x07, "BRIGHT")]                                       // the clean amp, preamp only
        case 0x0007_0079: return [(0x0B, "MASTER"), (0x08, "BOOST"), (0x07, "CONTOUR")]   // a bass amp
        case 0x0007_007A: return [(0x08, "BOOST"), (0x07, "CONTOUR")]                     // the bass amp, preamp only
        default: return [(0x0B, "MASTER"), (0x08, "SAG"), (0x07, "HUM"), (0x09, "BIAS"), (0x0A, "BIAS X")]
        }
    }

    static let specialDeepKnobModels: Set<UInt32> = [0x0007_006F, 0x0007_0070, 0x0007_0079, 0x0007_007A]

    private func ampParameters(_ type: UInt32) -> [ParameterInfo] {
        let labels = ampKnobLabels[type] ?? Self.ampPanelDefaultLabels
        let panel = zip(Self.ampPanelSlots, labels).map { ParameterInfo(id: 0x3F10_0000 | $0, name: $1) }
        let hasDeep = Self.specialDeepKnobModels.contains(type) || !preampOnly.contains(type)
        let deep = hasDeep ? Self.ampDeepKnobs(type).map { ParameterInfo(id: 0x3F10_0000 | $0.slot, name: $0.name, isMain: false) } : []
        return panel + deep
    }
}
