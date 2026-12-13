import Foundation
import HD500XKit

// Probe for the POD HD500X editor protocol. Only set, switch, load and store write to the pedal.

let usage = """
usage: hd500x-probe <command> [options]

  list                  Show connected POD HD500X/HD500 units and which drivers own their USB interfaces
  info                  Connect, show the current setlist/preset and read the global settings
  setlists              Show the eight setlist names and the 16 bytes each is stored as
  tempo [BPM]           Show the sound's tempo; with BPM (or 0xRAW), set it and read it back
  name-setlist SET NAME Rename setlist SET (1–8); prints the old name's bytes, reads the new one back
  dump [SET:PRESET]     Read a preset (default: the sound loaded now), print its blocks and save the
                        raw 4096-byte body. SET is 1-8, PRESET is a pedal name like 12B or an index 0-63.
       --out FILE       Where to save the body (default: ./preset-<slot>-<time>.bin)
  listen [SECONDS]      Print what the pedal reports while you turn knobs and press switches (default 30)
  backup [DIR]          Save all 8 setlists × 64 presets (+ the edit buffer) as raw bodies with an
                        index.json (default DIR: ./backup-<time>)
  restore DIR [--setlists 1,8] [--keep DIR]
                        Put a backup back: saves the pedal's presets first (default ./before-restore-<time>),
                        writes only presets that differ and reads each back, renames setlists
  decode FILE           Replay a HD500X_TRACE log offline: decode every received message as an event
  show FILE...          Print saved 4096-byte preset bodies (from dump or backup) without the pedal
  models [--all]        Show where model names come from; --all lists every model and its parameters

Writing (changes what the pedal plays; only `store` changes its memory):
  set BLOCK PARAM VALUE Turn a knob in the sound playing now. BLOCK is ampA ampB cabA cabB fx1…fx8;
                        PARAM is a name (DRIVE) or an id (0x3F100003); VALUE is 0…1, 63% or an integer
  switch BLOCK on|off   Switch a block on or off in the sound playing now
  model BLOCK MODEL     Change a block's model in the sound playing now (its name, or an id like 0x01070003)
  select SET:PRESET     Switch the pedal to a stored preset (discards unsaved edits)
  load FILE             Play a saved 4096-byte body (replaces the sound playing now; nothing is stored)
  store FILE SET:PRESET Store a saved body in a preset slot. The slot's old contents are saved first
       --keep DIR       (default ./replaced), then the slot is read back and compared
       --name NAME      Rename the preset before storing it

Set HD500X_TRACE=1 to print every USB message in hex.
"""

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("error: \(message)\n".utf8))
    exit(1)
}

func hex(_ value: UInt32) -> String { "0x" + String(value, radix: 16, uppercase: true) }

func connect() -> POD {
    do {
        let pod = try POD()
        print("Connected to \(pod.model) (IN packet size \(pod.transport.inPacketSize) bytes)")
        return pod
    } catch {
        fail("\(error)")
    }
}

func list() {
    let devices = USBTransport.scan()
    guard !devices.isEmpty else {
        print("No POD HD500X/HD500 found on USB. Connect it and switch it on.")
        return
    }
    for d in devices {
        let location = d.locationID.map { String(format: "0x%08X", $0) } ?? "?"
        print("\(d.model) — \(d.productName ?? "?"), serial \(d.serialNumber ?? "?"), USB location \(location)")
        if !d.deviceDrivers.isEmpty { print("  device driver(s): \(d.deviceDrivers.joined(separator: ", "))") }
        if d.interfaces.isEmpty {
            print("  not configured yet (normal on macOS; `info` configures it)")
        }
        for itf in d.interfaces {
            let owner = itf.drivers.isEmpty ? "free" : "owned by \(itf.drivers.joined(separator: ", "))"
            let role = itf.number == 0 ? "audio" : (itf.number == 1 ? "editor control" : "?")
            print("  interface \(itf.number) (\(role), class 0x\(String(itf.interfaceClass, radix: 16))): \(owner)")
        }
    }
}

func info() {
    let pod = connect()
    defer { pod.close() }
    do {
        if let location = try pod.currentLocation() {
            print("Current: \(location)")
        }
        let edit = try pod.readEditBuffer()
        print("Loaded sound: \"\(edit.name)\", tempo \(String(format: "%.1f", edit.tempo)) BPM")
    } catch {
        fail("\(error)")
    }
    print("\nGlobal settings (id: value as hex / int / float):")
    for id in UInt32(0)...0x29 {
        do {
            let raw = try pod.readGlobal(id, timeout: 0.7)
            let asFloat = Float(bitPattern: raw)
            let floatText = asFloat.isFinite && abs(asFloat) > 1e-6 && abs(asFloat) < 1e6 ? String(format: "%g", asFloat) : "-"
            let note = [2: "reference pitch", 8: "current preset", 9: "current setlist"][Int(id)].map { "  (\($0))" } ?? ""
            print(String(format: "  0x%02X: %@ / %u / %@%@", id, hex(raw), raw, floatText, note))
        } catch TransportError.timeout {
            print(String(format: "  0x%02X: no reply", id))
        } catch {
            fail("\(error)")
        }
    }
}

/// Setlist names, with the 16 bytes each is stored as.
func setlists() {
    let pod = connect()
    defer { pod.close() }
    do {
        for set in 0..<PresetLocation.setCount {
            let bytes = try pod.readSetNameBytes(set)
            print("  \(set + 1)  \(SetlistName.text(of: bytes).padding(toLength: 18, withPad: " ", startingAt: 0))\(bytes.map { String(format: "%02X", $0) }.joined(separator: " "))")
        }
    } catch {
        fail("\(error)")
    }
}

/// Shows the tempo of the sound playing, or sets it and reads it back.
func tempo(_ args: [String]) {
    let pod = connect()
    defer { pod.close() }
    func show(_ label: String) throws {
        let tempo = try pod.readEditBuffer().tempo
        print(String(format: "%@ %.3f BPM (0x%08X)", label, tempo, tempo.bitPattern))
    }
    do {
        try show("Before:")
        guard let text = args.first else { return }
        if text.hasPrefix("0x"), let raw = UInt32(text.dropFirst(2), radix: 16) {
            try pod.setTempo(Float(bitPattern: raw))
        } else if let bpm = Float(text) {
            try pod.setTempo(bpm)
        } else {
            fail("usage: tempo [BPM | 0xRAW]")
        }
        Thread.sleep(forTimeInterval: 0.3)
        try show("After: ")
    } catch {
        fail("\(error)")
    }
}

/// Renames a setlist and reads it back.
func nameSetlist(_ args: [String]) {
    guard args.count >= 2, let number = Int(args[0]), (1...PresetLocation.setCount).contains(number) else {
        fail("usage: name-setlist SET NAME   (SET is 1–8)")
    }
    let set = number - 1
    let pod = connect()
    defer { pod.close() }
    do {
        let before = try pod.readSetNameBytes(set)
        print("Was:  \(SetlistName.text(of: before))  [\(before.map { String(format: "%02X", $0) }.joined(separator: " "))]")
        let name = try pod.renameSet(set, to: args[1...].joined(separator: " "))
        let after = try pod.readSetNameBytes(set)
        print("Now:  \(name)  [\(after.map { String(format: "%02X", $0) }.joined(separator: " "))]")
    } catch {
        fail("\(error)")
    }
}

/// Model and parameter names, read from POD HD500X Edit when it's installed.
let catalog = ModelCatalog.load()

func modelLabel(_ block: Block) -> String {
    let kind: String
    switch block.slot {
    case .ampA, .ampB: kind = "Amp"
    case .cabA, .cabB: kind = "Cab"
    case .fx: kind = FXCategory(modelType: block.modelType)?.name ?? "FX"
    }
    let name = catalog.name(ofModel: block.modelType).map { " \"\($0)\"" } ?? ""
    return "\(kind)\(name) (\(hex(block.modelType)))"
}

func describe(_ body: PresetBody) {
    print("Name:  \"\(body.name)\"")
    print("Tempo: \(String(format: "%.2f", body.tempo)) BPM   inputs: \(body.input1Source) / \(body.input2Source)")
    print("Blocks:")
    for block in body.blocks {
        let label = block.slot.description.padding(toLength: 6, withPad: " ", startingAt: 0)
        if block.isEmpty {
            print("  \(label) empty")
            continue
        }
        let lane = block.lane.map { "\($0)" } ?? "lane \(block.laneRaw)"
        let fs = block.footswitch == 0 ? "" : (block.footswitch == 9 ? ", EXP toe switch" : ", FS\(block.footswitch)")
        print("  \(label) \(modelLabel(block)), \(block.isActive ? "on " : "off"), \(lane), pos \(block.position)\(fs)")
        for p in block.parameters {
            let ctl = p.controller == 0 ? "" : "  ctl \(p.controller) heel \(String(format: "%.3f", p.heel)) toe \(String(format: "%.3f", p.toe))"
            let value = p.isInteger ? "\(p.intValue) (int)" : String(format: "%.3f", p.value)
            let name = catalog.parameterName(p.id, model: block.modelType).map { "\($0) " } ?? ""
            print("         \(name)(\(hex(p.id))) = \(value)\(ctl)")
        }
    }
    print("First 64 bytes: \(body.bytes.prefix(64).hexString)")
}

func show(_ args: [String]) {
    guard !args.isEmpty else { fail("usage: hd500x-probe show FILE...") }
    for (i, path) in args.enumerated() {
        if i > 0 { print() }
        guard let data = FileManager.default.contents(atPath: path) else { fail("can't read \(path)") }
        do {
            print("\(path):")
            describe(try PresetBody(bytes: [UInt8](data)))
        } catch {
            fail("\(path): \(error)")
        }
    }
}

func models(_ args: [String]) {
    print("Model names: \(catalog.source)")
    if case let .lineSixEditor(path, _) = catalog.source { print("  read from \(path)") }
    print("  \(catalog.namedModelCount) models with names")
    if catalog.source == .builtIn {
        print("  Install POD HD500X Edit (or set HD500X_EDITOR_APP) to see Line 6's model names.")
    }
    guard args.contains("--all") else { return }
    for type in catalog.modelTypes {
        let family: String
        switch type >> 16 {
        case 0x0007: family = "Amp"
        case 0x0107: family = "Cab"
        default: family = FXCategory(modelType: type)?.name ?? "FX"
        }
        let params = catalog.parameters(ofModel: type).map(\.name).joined(separator: ", ")
        print(String(format: "  0x%08X  %@  %@", type, family.padding(toLength: 10, withPad: " ", startingAt: 0),
                     catalog.name(ofModel: type) ?? "?") + (params.isEmpty ? "" : "  [\(params)]"))
    }
}

func dump(_ args: [String]) {
    var slotText: String?
    var outPath: String?
    var i = 0
    while i < args.count {
        if args[i] == "--out", i + 1 < args.count {
            outPath = args[i + 1]
            i += 2
        } else {
            slotText = args[i]
            i += 1
        }
    }
    var location: PresetLocation?
    if let slotText {
        guard let parsed = PresetLocation(parsing: slotText) else {
            fail("can't read \"\(slotText)\": use SET:PRESET, e.g. 1:12B or 3:0")
        }
        location = parsed
    }

    let pod = connect()
    defer { pod.close() }
    do {
        let body = try location.map { try pod.readPreset(at: $0) } ?? pod.readEditBuffer()
        print(location.map { "Read \($0)" } ?? "Read the edit buffer (sound loaded now)")
        describe(body)
        let stamp = ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
        let slotName = location.map { "s\($0.set + 1)-\($0.bankName)" } ?? "editbuffer"
        let path = outPath ?? "preset-\(slotName)-\(stamp).bin"
        try Data(body.bytes).write(to: URL(fileURLWithPath: path))
        print("Saved raw body to \(path)")
    } catch {
        fail("\(error)")
    }
}

func listen(_ args: [String]) {
    let seconds = args.first.flatMap(Double.init) ?? 30
    let pod = connect()
    defer { pod.close() }
    pod.onEvent { event in print("  \(event)") }
    print("Listening for \(Int(seconds)) s: turn knobs, press footswitches, change presets on the pedal…")
    let deadline = Date().addingTimeInterval(seconds)
    while Date() < deadline, !pod.transport.isClosed {
        Thread.sleep(forTimeInterval: 0.1)
    }
    if pod.transport.isClosed { print("The pedal disconnected.") }
}

// MARK: Writing

func parseBlock(_ text: String) -> BlockSlot {
    let t = text.lowercased().replacingOccurrences(of: " ", with: "")
    switch t {
    case "ampa": return .ampA
    case "ampb": return .ampB
    case "caba": return .cabA
    case "cabb": return .cabB
    default:
        if t.hasPrefix("fx"), let n = Int(t.dropFirst(2)), (1...8).contains(n) { return .fx(n) }
        fail("unknown block \"\(text)\": use ampA ampB cabA cabB fx1…fx8")
    }
}

func readBody(_ path: String) -> PresetBody {
    guard let data = FileManager.default.contents(atPath: path) else { fail("can't read \(path)") }
    do { return try PresetBody(bytes: [UInt8](data)) } catch { fail("\(path): \(error)") }
}

func liveBlock(_ pod: POD, _ slot: BlockSlot) -> Block {
    do {
        let body = try pod.readEditBuffer()
        guard let block = body.blocks.first(where: { $0.slot == slot }), !block.isEmpty else { fail("\(slot) is empty") }
        return block
    } catch {
        fail("can't read the edit buffer: \(error)")
    }
}

func setParameter(_ args: [String]) {
    guard args.count == 3 else { fail("usage: hd500x-probe set BLOCK PARAM VALUE") }
    let slot = parseBlock(args[0])
    let pod = connect()
    defer { pod.close() }
    let block = liveBlock(pod, slot)
    let wanted = args[1].uppercased()
    let parameter = block.parameters.first { p in
        if let id = UInt32(wanted.replacingOccurrences(of: "0X", with: ""), radix: 16), wanted.hasPrefix("0X") { return p.id == id }
        return catalog.parameterName(p.id, model: block.modelType)?.uppercased() == wanted
    }
    guard let parameter else {
        let names = block.parameters.map { catalog.parameterName($0.id, model: block.modelType) ?? hex($0.id) }
        fail("\(slot) (\(modelLabel(block))) has no parameter \(args[1]). It has: \(names.joined(separator: ", "))")
    }
    let name = catalog.parameterName(parameter.id, model: block.modelType) ?? hex(parameter.id)
    do {
        if parameter.isInteger {
            guard let value = Int32(args[2]) else { fail("\(name) takes an integer") }
            print("\(slot) \(name): \(parameter.intValue) → \(value)")
            try pod.setParameter(slot, id: parameter.id, intValue: value)
        } else {
            let text = args[2]
            guard let number = Float(text.hasSuffix("%") ? String(text.dropLast()) : text) else { fail("bad value \(text)") }
            let value = text.hasSuffix("%") ? number / 100 : number
            guard (0...1).contains(value) else { fail("\(name) takes 0…1 (or 0%…100%)") }
            print("\(slot) \(name): \(String(format: "%.3f", parameter.value)) → \(String(format: "%.3f", value))")
            try pod.setParameter(slot, id: parameter.id, value: value)
        }
        Thread.sleep(forTimeInterval: 0.2)
        let now = liveBlock(pod, slot).parameters.first { $0.id == parameter.id }!
        print("Read back: \(now.isInteger ? "\(now.intValue)" : String(format: "%.3f", now.value))")
    } catch {
        fail("\(error)")
    }
}

func switchBlock(_ args: [String]) {
    guard args.count == 2, ["on", "off"].contains(args[1].lowercased()) else { fail("usage: hd500x-probe switch BLOCK on|off") }
    let slot = parseBlock(args[0])
    let on = args[1].lowercased() == "on"
    let pod = connect()
    defer { pod.close() }
    let block = liveBlock(pod, slot)
    print("\(slot) \(modelLabel(block)): \(block.isActive ? "on" : "off") → \(on ? "on" : "off")")
    // "On" sent to a block that's already on switches it off, so only send a change.
    guard block.isActive != on else { print("Already \(on ? "on" : "off")"); return }
    do {
        try pod.setBlockActive(slot, on)
        Thread.sleep(forTimeInterval: 0.2)
        print("Read back: \(liveBlock(pod, slot).isActive ? "on" : "off")")
    } catch {
        fail("\(error)")
    }
}

func changeModel(_ args: [String]) {
    guard args.count == 2 else { fail("usage: hd500x-probe model BLOCK MODEL") }
    let slot = parseBlock(args[0])
    let wanted = args[1]
    let type = wanted.lowercased().hasPrefix("0x") ? UInt32(wanted.dropFirst(2), radix: 16)
        : catalog.modelTypes.first { catalog.name(ofModel: $0)?.caseInsensitiveCompare(wanted) == .orderedSame }
    guard let type else { fail("no model named \(wanted); see hd500x-probe models --all") }
    let pod = connect()
    defer { pod.close() }
    let block = liveBlock(pod, slot)
    guard type >> 24 == block.modelType >> 24 else { fail("\(slot) can't hold \(hex(type))") }
    print("\(slot): \(modelLabel(block)) → \(catalog.name(ofModel: type) ?? hex(type))")
    do {
        try pod.setModel(slot, modelType: type)
        Thread.sleep(forTimeInterval: 0.4)
        let now = liveBlock(pod, slot)
        print("Read back: \(modelLabel(now)), \(now.parameters.count) parameters")
    } catch {
        fail("\(error)")
    }
}

func select(_ args: [String]) {
    guard args.count == 1, let location = PresetLocation(parsing: args[0]) else { fail("usage: hd500x-probe select SET:PRESET") }
    let pod = connect()
    defer { pod.close() }
    pod.onEvent { event in print("  \(event)") }
    do {
        try pod.select(location)
        Thread.sleep(forTimeInterval: 1.5)
        print("Now at \(try pod.currentLocation().map { "\($0)" } ?? "?"): \"\(try pod.readEditBuffer().name)\"")
    } catch {
        fail("\(error)")
    }
}

func load(_ args: [String]) {
    guard args.count == 1 else { fail("usage: hd500x-probe load FILE") }
    let body = readBody(args[0])
    let pod = connect()
    defer { pod.close() }
    do {
        try pod.loadIntoEditBuffer(body)
        let now = try pod.readEditBuffer()
        print("Playing \"\(body.name)\" (not stored). Read back \(now.bytes == body.bytes ? "identical" : "with differences").")
    } catch {
        fail("\(error)")
    }
}

func store(_ args: [String]) {
    var rest = args
    var keep = "replaced"
    var newName: String?
    while let i = rest.firstIndex(where: { $0 == "--keep" || $0 == "--name" }), i + 1 < rest.count {
        if rest[i] == "--keep" { keep = rest[i + 1] } else { newName = rest[i + 1] }
        rest.removeSubrange(i...(i + 1))
    }
    guard rest.count == 2, let location = PresetLocation(parsing: rest[1]) else {
        fail("usage: hd500x-probe store FILE SET:PRESET [--keep DIR] [--name NAME]")
    }
    var body = readBody(rest[0])
    if let newName { body.setName(newName) }
    let pod = connect()
    defer { pod.close() }
    do {
        let old = try pod.readPreset(at: location)
        print("Replacing \"\(old.name)\" in \(location) with \"\(body.name)\"…")
        let saved = try pod.store(body, at: location, keepingPreviousIn: URL(fileURLWithPath: keep))
        print("Stored and read back identical. The old contents are in \(saved.path)")
    } catch {
        fail("\(error)")
    }
}

func timestamp() -> String {
    ISO8601DateFormatter().string(from: Date()).replacingOccurrences(of: ":", with: "")
}

func backup(_ args: [String]) {
    let dir = URL(fileURLWithPath: args.first ?? "backup-\(timestamp())")
    let pod = connect()
    defer { pod.close() }
    let started = Date()
    do {
        let result = try pod.backup(to: dir) { p in
            if p.done % 64 == 0 { print("  \(p.done)/\(p.total)") }
        }
        for (i, name) in result.setlistNames.enumerated() {
            print("Setlist \(i + 1)\(name.isEmpty ? "" : " \"\(name)\"")")
        }
        if let error = result.error { print("Stopped early: \(error)") }
        print("Saved \(result.presetCount) presets to \(dir.path) in \(Int(Date().timeIntervalSince(started))) s")
        if !result.isComplete { exit(1) }
    } catch {
        fail("backup failed: \(error)")
    }
}

/// Puts a backup folder back on the pedal: saves what's there first, writes only presets that
/// differ (reading each back), renames setlists whose names differ.
func restore(_ args: [String]) {
    var rest = args
    var keep: String?
    var only: [Int]?
    while let i = rest.firstIndex(where: { $0 == "--keep" || $0 == "--setlists" }), i + 1 < rest.count {
        if rest[i] == "--keep" {
            keep = rest[i + 1]
        } else {
            only = rest[i + 1].split(separator: ",").compactMap { Int($0).map { $0 - 1 } }
        }
        rest.removeSubrange(i...(i + 1))
    }
    guard rest.count == 1 else { fail("usage: hd500x-probe restore DIR [--setlists 1,8] [--keep DIR]") }
    let backup: SavedBackup
    do { backup = try SavedBackup(directory: URL(fileURLWithPath: rest[0])) } catch { fail("\(error)") }
    let setlists = only ?? backup.setlists
    let previous = URL(fileURLWithPath: keep ?? "before-restore-\(timestamp())")
    let pod = connect()
    defer { pod.close() }
    let started = Date()
    do {
        let session = try RestoreSession(pod: pod, backup: backup, setlists: setlists, previousDirectory: previous)
        print("Restoring setlists \(session.setlists.map { "\($0 + 1)" }.joined(separator: ", ")) from \(backup.directory.path)")
        while let step = session.step() {
            switch step.phase {
            case .checking where step.done % 64 == 0: print("  checked \(step.done)/\(step.total)")
            case .writing: print("  wrote \(step.location.map { "\($0)" } ?? "") “\(step.preset?.name ?? "")” (\(step.done)/\(step.total))")
            default: break
            }
        }
        let result = session.finish()
        for rename in result.renamed { print("  renamed setlist \(rename.set + 1) to “\(rename.name)”") }
        print("Checked \(result.checked) presets, wrote \(result.written.count), renamed \(result.renamed.count) setlists in \(Int(Date().timeIntervalSince(started))) s.")
        print("What the pedal had before is in \(result.previous.path)")
        if let error = result.error { fail("stopped: \(error)") }
    } catch {
        fail("\(error)")
    }
}

/// Decodes the received messages in a trace log (lines like `[usb] ← name [20 B] 04 00 …`).
/// Messages the trace shortened (`…`) are counted but can't be decoded.
func decode(_ args: [String]) {
    guard let path = args.first, let text = try? String(contentsOfFile: path, encoding: .utf8) else {
        fail("usage: hd500x-probe decode FILE")
    }
    var counts: [String: Int] = [:]
    var truncated = 0
    var unrecognised = 0
    for line in text.split(separator: "\n") where line.hasPrefix("[usb] ←") {
        guard let close = line.range(of: " B] ") else { continue }
        let hexPart = line[close.upperBound...]
        if hexPart.hasSuffix("…") { truncated += 1; continue }
        let bytes = hexPart.split(separator: " ").compactMap { UInt8($0, radix: 16) }
        guard let message = try? Message(bytes: bytes) else { continue }
        let event = PODEvent(message)
        if case .other = event { unrecognised += 1 }
        let kind = String(describing: event).split(separator: ":").first.map(String.init) ?? "?"
        counts[message.isReply ? "reply" : kind.hasPrefix("preset ") && kind.hasSuffix("selected") ? "preset N selected" : kind, default: 0] += 1
        print(message.isReply ? "  (reply) \(message)" : "  \(event)")
    }
    print("\nSummary:")
    for (kind, n) in counts.sorted(by: { $0.value > $1.value }) { print(String(format: "%6d  %@", n, kind)) }
    print("unrecognised: \(unrecognised), shortened by the trace (not decoded): \(truncated)")
}

setvbuf(stdout, nil, _IOLBF, 0)
var arguments = CommandLine.arguments.dropFirst()
guard let command = arguments.popFirst() else {
    print(usage)
    exit(0)
}
switch command {
case "list": list()
case "info": info()
case "setlists": setlists()
case "tempo": tempo(Array(arguments))
case "name-setlist": nameSetlist(Array(arguments))
case "dump": dump(Array(arguments))
case "listen": listen(Array(arguments))
case "backup": backup(Array(arguments))
case "restore": restore(Array(arguments))
case "decode": decode(Array(arguments))
case "show": show(Array(arguments))
case "models": models(Array(arguments))
case "set": setParameter(Array(arguments))
case "switch": switchBlock(Array(arguments))
case "model": changeModel(Array(arguments))
case "select": select(Array(arguments))
case "load": load(Array(arguments))
case "store": store(Array(arguments))
case "-h", "--help", "help": print(usage)
default:
    print(usage)
    exit(2)
}
