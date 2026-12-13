import Foundation

/// Reads model and parameter names from an installed copy of Line 6's POD HD500X Edit, so this
/// project never has to bundle Line 6's data. Read-only; nothing in the editor is changed.
///
/// What it reads (layout worked out from POD HD500X Edit 2.27, x86_64):
/// - `Resources/*.lang`: XML string tables keyed by four-letter codes (`MDLS` model names,
///   `PRMS` parameter names).
/// - Amp and cab records in the program's constant data: model type at -12 from the model's code,
///   its picture at +8 (`0x0001_nnnn`, picture nnnn in `App.imb`), the six amp-panel knob labels at +48.
/// - FX lists: `[code][model type]` pairs.
/// - `FXModels`, the FX parameter table. It's zero-filled data that the program fills at startup
///   with `mov [rip+disp], imm` instructions, so it is rebuilt by replaying those stores.
///   Entries are 0x31C bytes: model type at +0, picture at +0x38, up to 6 main knobs (0x4C bytes
///   each) from +0x50, up to 5 secondary settings (0x34 bytes each) from +0x218.
/// - `Resources/App.imb`: the pictures (see `LineSixPictures`).
enum LineSixEditorReader {
    enum Failure: Error, CustomStringConvertible {
        case notAnEditor(String)
        case unreadable(String)

        var description: String {
            switch self {
            case .notAnEditor(let s): return "not a Line 6 POD HD editor: \(s)"
            case .unreadable(let s): return "can't read the editor: \(s)"
            }
        }
    }

    static func candidateApps() -> [URL] {
        let fm = FileManager.default
        var paths: [String] = []
        if let override = ProcessInfo.processInfo.environment["HD500X_EDITOR_APP"] { paths.append(override) }
        let home = fm.homeDirectoryForCurrentUser.path
        for root in ["/Applications/Line6", "/Applications", "\(home)/Applications/Line6", "\(home)/Applications"] {
            for name in ["POD HD500X Edit.app", "POD HD500 Edit.app"] { paths.append("\(root)/\(name)") }
        }
        return paths.filter { fm.fileExists(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    static func read(app: URL) throws -> ModelCatalog {
        let contents = app.appendingPathComponent("Contents")
        guard let info = NSDictionary(contentsOf: contents.appendingPathComponent("Info.plist")),
              let executable = info["CFBundleExecutable"] as? String else {
            throw Failure.notAnEditor(app.path)
        }
        let version = info["CFBundleShortVersionString"] as? String ?? "?"
        let resources = contents.appendingPathComponent("Resources")
        guard let langFile = try FileManager.default.contentsOfDirectory(atPath: resources.path)
            .first(where: { $0.hasSuffix(".lang") }) else {
            throw Failure.notAnEditor("no string table in \(app.lastPathComponent)")
        }
        let strings = try LangFile.parse(Data(contentsOf: resources.appendingPathComponent(langFile)))
        guard let modelStrings = strings["MDLS"], !modelStrings.isEmpty else {
            throw Failure.notAnEditor("no model names in \(langFile)")
        }
        let parameterStrings = strings["PRMS"] ?? [:]
        let binary = try MachOFile(data: Data(contentsOf: contents.appendingPathComponent("MacOS/\(executable)")))

        let tables = modelTables(in: binary.bytes, modelStrings: modelStrings, parameterStrings: parameterStrings)
        guard !tables.names.isEmpty else { throw Failure.notAnEditor("no model tables found") }
        let fx = (try? fxParameters(in: binary, knownFX: Set(tables.names.keys.filter { $0 >> 24 == 0x02 }),
                                    parameterStrings: parameterStrings)) ?? (parameters: [:], pictures: [:])
        // Pictures are a bonus: names still load if the picture bundle is missing or unreadable.
        let pictures = try? LineSixPictures(file: resources.appendingPathComponent("App.imb"))
        let modelPictures = pictures.map { bundle in
            tables.pictures.merging(fx.pictures) { a, _ in a }.filter { bundle.entries[$0.value] != nil }
        } ?? [:]
        // Line 6 names every preamp-only amp "… Pre"; in 501 stored amps that matched exactly the
        // ones without power-amp parameters.
        let preampOnly = Set(tables.names.filter { $0.key >> 16 == 0x0007 && $0.value.hasSuffix(" Pre") }.keys)
        let mics = tables.mics.map { mic in
            (name: mic.name, picture: mic.picture.flatMap { pictures?.entries[$0] != nil ? $0 : nil })
        }
        let cabSettingNames = Dictionary(uniqueKeysWithValues: CabSetting.allCases.compactMap { s in
            parameterStrings[s.nameCode].map { (s, $0) }
        })
        return ModelCatalog(source: .lineSixEditor(path: app.path, version: version),
                            modelNames: tables.names, fxParameters: fx.parameters, ampKnobLabels: tables.ampKnobs,
                            preampOnly: preampOnly, modelPictures: modelPictures, pictures: pictures,
                            mics: mics, cabSettingNames: cabSettingNames, menuWords: strings["MENU"] ?? [:])
    }

    // MARK: Model tables

    /// Four-letter code as the program stores it: a little-endian word of the code read big-endian.
    static func codeValue(_ code: String) -> UInt32? {
        let u = Array(code.utf8)
        guard u.count == 4 else { return nil }
        return UInt32(u[0]) << 24 | UInt32(u[1]) << 16 | UInt32(u[2]) << 8 | UInt32(u[3])
    }

    static func codeString(_ value: UInt32) -> String {
        String(decoding: [UInt8(value >> 24), UInt8(value >> 16 & 0xFF), UInt8(value >> 8 & 0xFF), UInt8(value & 0xFF)],
               as: UTF8.self)
    }

    static func modelTables(in bytes: [UInt8], modelStrings: [String: String], parameterStrings: [String: String])
        -> (names: [UInt32: String], ampKnobs: [UInt32: [String]], pictures: [UInt32: UInt16],
            mics: [(name: String, picture: UInt16?)]) {
        var codes: [UInt32: String] = [:]
        for code in modelStrings.keys { if let v = codeValue(code) { codes[v] = code } }
        var names: [UInt32: String] = [:]
        var ampKnobs: [UInt32: [String]] = [:]
        var pictures: [UInt32: UInt16] = [:]
        var recordOffsets: [UInt32: Int] = [:]
        func family(_ t: UInt32) -> UInt32 { t >> 16 }

        var o = 12
        while o + 72 <= bytes.count {
            defer { o += 4 }
            guard let code = codes[bytes.u32LE(at: o)], let name = modelStrings[code] else { continue }
            let next = bytes.u32LE(at: o + 4)
            if next >> 24 == 0x02, next & 0xFFFF != 0xFFFF {                    // FX list entry
                if names[next] == nil { names[next] = name }
                continue
            }
            let type = bytes.u32LE(at: o - 12), type2 = bytes.u32LE(at: o - 8)
            guard [0x0007, 0x0107].contains(family(type)), family(type2) == family(type),
                  type & 0xFFFF != 0xFFFF, names[type] == nil else { continue }
            names[type] = name                                                   // amp or cab record
            recordOffsets[type] = o
            if let picture = pictureID(bytes.u32LE(at: o + 8)) { pictures[type] = picture }
            if family(type) == 0x0007 {
                let labels = (0..<6).compactMap { parameterStrings[codeString(bytes.u32LE(at: o + 48 + 4 * $0))] }
                if labels.count == 6 { ampKnobs[type] = labels }
            }
        }
        return (names, ampKnobs, pictures, mics(in: bytes, firstCab: recordOffsets[0x0107_0000],
                                                secondCab: recordOffsets[0x0107_0001], names: modelStrings, codes: codes))
    }

    /// The 8 mics, in the order the pedal numbers them. Their records sit just before the cab
    /// records, laid out the same way, with the mic number (0–7) as the type:
    /// `[n][n][7fffffff][code][0][picture]`, then an empty record, then the cabs.
    static func mics(in bytes: [UInt8], firstCab: Int?, secondCab: Int?, names: [String: String],
                     codes: [UInt32: String]) -> [(name: String, picture: UInt16?)] {
        guard let firstCab, let secondCab, secondCab > firstCab, secondCab - firstCab <= 0x200 else { return [] }
        let stride = secondCab - firstCab
        var found: [Int: (name: String, picture: UInt16?)] = [:]
        var o = firstCab - 2 * stride                    // skip the empty record before the cabs
        while o >= 12, found.count < CabSetting.micCount {
            let n = bytes.u32LE(at: o - 12)
            guard n < UInt32(CabSetting.micCount), bytes.u32LE(at: o - 8) == n, found[Int(n)] == nil,
                  let code = codes[bytes.u32LE(at: o)], let name = names[code] else { break }
            found[Int(n)] = (name, pictureID(bytes.u32LE(at: o + 8)))
            o -= stride
        }
        guard found.count == CabSetting.micCount else { return [] }
        return (0..<CabSetting.micCount).map { found[$0]! }
    }

    /// Picture references are `0x0001_nnnn`, nnnn being the picture's id in `App.imb`.
    static func pictureID(_ value: UInt32) -> UInt16? {
        value >> 16 == 1 && value & 0xFFFF != 0 ? UInt16(value & 0xFFFF) : nil
    }

    // MARK: FX parameters

    static let fxEntrySize = 0x31C

    static func fxParameters(in binary: MachOFile, knownFX: Set<UInt32>, parameterStrings: [String: String])
        throws -> (parameters: [UInt32: [ParameterInfo]], pictures: [UInt32: UInt16]) {
        guard binary.isX86_64, let text = binary.text,
              let start = binary.symbols["__ZL8FXModels"] else { return ([:], [:]) }
        let end = min(binary.nextSymbolAddress(after: start) ?? start + 0x20000, start + 0x40000)
        let image = replayStores(code: text.bytes, codeAddress: text.address, target: start..<end)

        var result: [UInt32: [ParameterInfo]] = [:]
        var pictures: [UInt32: UInt16] = [:]
        var base = 0
        while base + fxEntrySize <= image.count {
            let type = image.u32LE(at: base)
            if type == 0x7FFF_FFFF { break }
            if knownFX.contains(type) {
                var list: [ParameterInfo] = []
                for i in 0..<6 {
                    let o = base + 0x50 + i * 0x4C
                    list += parameter(id: image.u32LE(at: o), format: image.u32LE(at: o + 0x10),
                                      code: image.u32LE(at: o + 0x3C), isMain: true, names: parameterStrings)
                }
                for i in 0..<5 {
                    let o = base + 0x218 + i * 0x34
                    list += parameter(id: image.u32LE(at: o), format: image.u32LE(at: o + 0x10),
                                      code: image.u32LE(at: o + 0x30), isMain: false, names: parameterStrings)
                }
                result[type] = list
                if let picture = pictureID(image.u32LE(at: base + 0x38)) { pictures[type] = picture }
            }
            base += fxEntrySize
        }
        // If the layout didn't match (another editor version), use none rather than wrong names.
        guard result.count * 10 >= knownFX.count * 9 else { return ([:], [:]) }
        return (result, pictures)
    }

    private static func parameter(id: UInt32, format: UInt32, code: UInt32, isMain: Bool,
                                  names: [String: String]) -> [ParameterInfo] {
        guard id >> 24 == 0x3F, let name = names[codeString(code)] else { return [] }
        return [ParameterInfo(id: id, name: name, format: format, isMain: isMain)]
    }

    /// Rebuilds memory in `target` from the x86-64 stores that fill it:
    /// `C7 05 disp32 imm32` (dword), `C6 05 disp32 imm8` (byte), `48 C7 05 disp32 imm32` (qword).
    /// The sweep skips past each store it applies, so bytes inside one are never read as another.
    static func replayStores(code: [UInt8], codeAddress: UInt64, target: Range<UInt64>) -> [UInt8] {
        var image = [UInt8](repeating: 0, count: Int(target.upperBound - target.lowerBound))
        var i = 0
        while i + 7 <= code.count {
            let length: Int, width: Int, dispAt: Int
            if code[i] == 0xC7, code[i + 1] == 0x05 { (length, width, dispAt) = (10, 4, 2) }
            else if code[i] == 0xC6, code[i + 1] == 0x05 { (length, width, dispAt) = (7, 1, 2) }
            else if code[i] == 0x48, code[i + 1] == 0xC7, code[i + 2] == 0x05 { (length, width, dispAt) = (11, 8, 3) }
            else { i += 1; continue }
            guard i + length <= code.count else { break }
            let disp = Int64(Int32(bitPattern: code.u32LE(at: i + dispAt)))
            let address = Int64(codeAddress) + Int64(i + length) + disp
            guard address >= Int64(target.lowerBound), address + Int64(width) <= Int64(target.upperBound) else {
                i += 1
                continue
            }
            let at = Int(address - Int64(target.lowerBound))
            let immAt = i + dispAt + 4
            switch width {
            case 1: image[at] = code[immAt]
            case 4: for k in 0..<4 { image[at + k] = code[immAt + k] }
            default:
                let imm = Int64(Int32(bitPattern: code.u32LE(at: immAt)))      // sign-extended
                for k in 0..<8 { image[at + k] = UInt8(truncatingIfNeeded: imm >> (8 * Int64(k))) }
            }
            i += length
        }
        return image
    }
}

/// The parts of a 64-bit Mach-O program the reader needs: `__TEXT,__text` and defined symbols.
struct MachOFile {
    struct Text {
        let address: UInt64
        let bytes: [UInt8]
    }

    let bytes: [UInt8]
    let isX86_64: Bool
    private(set) var text: Text?
    private(set) var symbols: [String: UInt64] = [:]
    private var addresses: [UInt64] = []

    init(data: Data) throws {
        var file = [UInt8](data)
        guard file.count >= 32 else { throw LineSixEditorReader.Failure.unreadable("file too short") }
        if file.u32BE(at: 0) == 0xCAFE_BABE {                     // universal: pick the Intel slice
            let count = Int(file.u32BE(at: 4))
            var slice: Range<Int>?
            for k in 0..<count where 8 + 20 * k + 20 <= file.count {
                let at = 8 + 20 * k
                if file.u32BE(at: at) == 0x0100_0007 {
                    let offset = Int(file.u32BE(at: at + 8)), size = Int(file.u32BE(at: at + 12))
                    if offset + size <= file.count { slice = offset..<(offset + size) }
                }
            }
            guard let slice else { throw LineSixEditorReader.Failure.unreadable("no x86_64 slice") }
            file = Array(file[slice])
        }
        guard file.count >= 32, file.u32LE(at: 0) == 0xFEED_FACF else {
            throw LineSixEditorReader.Failure.unreadable("not a 64-bit Mach-O program")
        }
        bytes = file
        isX86_64 = file.u32LE(at: 4) == 0x0100_0007

        var at = 32
        var symtab: (offset: Int, count: Int, strings: Int, stringsSize: Int)?
        for _ in 0..<file.u32LE(at: 16) {
            guard at + 8 <= file.count else { break }
            let command = file.u32LE(at: at), size = Int(file.u32LE(at: at + 4))
            guard size >= 8, at + size <= file.count else { break }
            if command == 0x19, at + 72 <= file.count {                                 // LC_SEGMENT_64
                let sections = Int(file.u32LE(at: at + 64))
                for s in 0..<sections {
                    let sect = at + 72 + 80 * s
                    guard sect + 80 <= at + size else { break }
                    if file.cString(at: sect, max: 16) == "__text", file.cString(at: sect + 16, max: 16) == "__TEXT" {
                        let address = file.u64LE(at: sect + 32), length = Int(file.u64LE(at: sect + 40))
                        let offset = Int(file.u32LE(at: sect + 48))
                        if offset + length <= file.count {
                            text = Text(address: address, bytes: Array(file[offset..<(offset + length)]))
                        }
                    }
                }
            } else if command == 0x2, at + 24 <= file.count {                           // LC_SYMTAB
                symtab = (Int(file.u32LE(at: at + 8)), Int(file.u32LE(at: at + 12)),
                          Int(file.u32LE(at: at + 16)), Int(file.u32LE(at: at + 20)))
            }
            at += size
        }

        if let symtab {
            for k in 0..<symtab.count {
                let entry = symtab.offset + 16 * k
                guard entry + 16 <= file.count else { break }
                let type = file[entry + 4]
                guard type & 0xE0 == 0, type & 0x0E == 0x0E else { continue }        // defined in a section
                let value = file.u64LE(at: entry + 8)
                addresses.append(value)
                let nameAt = symtab.strings + Int(file.u32LE(at: entry))
                if nameAt < min(file.count, symtab.strings + symtab.stringsSize) {
                    symbols[file.cString(at: nameAt, max: 256)] = value
                }
            }
            addresses.sort()
        }
    }

    func nextSymbolAddress(after address: UInt64) -> UInt64? {
        var lo = 0, hi = addresses.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if addresses[mid] <= address { lo = mid + 1 } else { hi = mid }
        }
        return lo < addresses.count ? addresses[lo] : nil
    }
}

/// Line 6 `.lang` string tables: `<L6StringGroup ID="MDLS"><L6StringEntry ID="aBDN" eng="…"/>`.
enum LangFile {
    static func parse(_ data: Data) throws -> [String: [String: String]] {
        let delegate = Delegate()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        guard parser.parse() else {
            throw LineSixEditorReader.Failure.unreadable(parser.parserError.map { "\($0)" } ?? "string table")
        }
        return delegate.groups
    }

    private final class Delegate: NSObject, XMLParserDelegate {
        var groups: [String: [String: String]] = [:]
        private var group: String?

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String] = [:]) {
            switch name {
            case "L6StringGroup": group = attributes["ID"]
            case "L6StringEntry":
                if let group, let id = attributes["ID"], let text = attributes["eng"] { groups[group, default: [:]][id] = text }
            default: break
            }
        }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "L6StringGroup" { group = nil }
        }
    }
}

extension Array where Element == UInt8 {
    func u32BE(at i: Int) -> UInt32 {
        guard i >= 0, i + 4 <= count else { return 0 }
        return UInt32(self[i]) << 24 | UInt32(self[i + 1]) << 16 | UInt32(self[i + 2]) << 8 | UInt32(self[i + 3])
    }

    func u64LE(at i: Int) -> UInt64 {
        guard i >= 0, i + 8 <= count else { return 0 }
        return UInt64(u32LE(at: i)) | UInt64(u32LE(at: i + 4)) << 32
    }

    func cString(at i: Int, max: Int) -> String {
        guard i >= 0, i < count else { return "" }
        var end = i
        while end < Swift.min(count, i + max), self[end] != 0 { end += 1 }
        return String(decoding: self[i..<end], as: UTF8.self)
    }
}
