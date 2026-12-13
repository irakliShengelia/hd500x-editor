import Foundation

public enum BackupReadError: Error, Equatable, CustomStringConvertible {
    case noPresets(String)
    case wrongSize(file: String, size: Int)

    public var description: String {
        switch self {
        case .noPresets(let folder): return "“\(folder)” has no presets saved in it (files like s1-12B.bin)"
        case let .wrongSize(file, size): return "\(file) is \(size) bytes, not a 4096-byte preset"
        }
    }
}

/// A backup folder read back from disk: its presets by place, and its setlist names. Reads what
/// `BackupSession` saves (`index.json` and `s1-12B.bin` files), or just the files.
public struct SavedBackup: Sendable {
    public let directory: URL
    public let created: Date?
    public let note: String?
    /// By setlist (0-based); "" where the backup has no name.
    public let setlistNames: [String]
    public let presets: [PresetLocation: PresetBody]

    public init(directory: URL) throws {
        var files: [(PresetLocation, String)] = []
        var names = [String](repeating: "", count: PresetLocation.setCount)
        var created: Date?
        var note: String?
        if let data = try? Data(contentsOf: directory.appendingPathComponent("index.json")),
           let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            created = (manifest["created"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
            note = manifest["note"] as? String
            for (set, name) in ((manifest["setlists"] as? [String]) ?? []).prefix(PresetLocation.setCount).enumerated() {
                names[set] = name
            }
            for entry in manifest["presets"] as? [[String: Any]] ?? [] {
                guard let set = entry["setlist"] as? Int, let preset = entry["preset"] as? String,
                      let file = entry["file"] as? String,
                      let location = PresetLocation(parsing: "\(set):\(preset)") else { continue }
                files.append((location, (file as NSString).lastPathComponent)) // never outside the folder
            }
        }
        if files.isEmpty {
            let listing = (try? FileManager.default.contentsOfDirectory(atPath: directory.path)) ?? []
            files = listing.compactMap { file in Self.location(ofFile: file).map { ($0, file) } }
        }
        var presets: [PresetLocation: PresetBody] = [:]
        for (location, file) in files {
            let data = try Data(contentsOf: directory.appendingPathComponent(file))
            guard data.count == PresetLayout.size else { throw BackupReadError.wrongSize(file: file, size: data.count) }
            presets[location] = try PresetBody(bytes: Array(data))
        }
        guard !presets.isEmpty else { throw BackupReadError.noPresets(directory.lastPathComponent) }
        self.directory = directory
        self.created = created
        self.note = note
        self.setlistNames = names
        self.presets = presets
    }

    /// "s1-12B.bin" → setlist 1, 12B.
    static func location(ofFile file: String) -> PresetLocation? {
        guard file.hasPrefix("s"), file.hasSuffix(".bin") else { return nil }
        let parts = file.dropFirst().dropLast(4).split(separator: "-")
        guard parts.count == 2 else { return nil }
        return PresetLocation(parsing: "\(parts[0]):\(parts[1])")
    }

    /// The setlists (0-based) the backup has presets for.
    public var setlists: [Int] { Set(presets.keys.map(\.set)).sorted() }

    public func presetCount(inSetlist set: Int) -> Int { presets.keys.filter { $0.set == set }.count }

    /// The places in `setlists` whose preset differs from `current` (byte for byte), in order.
    public func differences(from current: [PresetLocation: PresetBody], in setlists: [Int]) -> [PresetLocation] {
        presets.keys.filter { setlists.contains($0.set) && current[$0]?.bytes != presets[$0]?.bytes }
            .sorted { ($0.set, $0.preset) < ($1.set, $1.preset) }
    }

    /// The setlists in `setlists` to rename, and to what: only where both names are known and differ.
    public func renames(from current: [String], in setlists: [Int]) -> [(set: Int, name: String)] {
        setlists.sorted().compactMap { set in
            guard set < setlistNames.count, set < current.count else { return nil }
            let wanted = SetlistName.storable(setlistNames[set])
            let now = current[set].trimmingCharacters(in: .whitespaces)
            return wanted.isEmpty || now.isEmpty || wanted == now ? nil : (set, wanted)
        }
    }
}

extension SavedBackup {
    /// What a backup folder holds, from its `index.json` alone (quick to list many).
    public struct Summary: Sendable {
        public let directory: URL
        public let created: Date?
        public let note: String?
        public let setlistNames: [String]
        public let presetCount: Int
        public let setlists: [Int]

        public init?(directory: URL) {
            guard let data = try? Data(contentsOf: directory.appendingPathComponent("index.json")),
                  let manifest = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let presets = manifest["presets"] as? [[String: Any]], !presets.isEmpty else { return nil }
            self.directory = directory
            created = (manifest["created"] as? String).flatMap { ISO8601DateFormatter().date(from: $0) }
            note = manifest["note"] as? String
            setlistNames = manifest["setlists"] as? [String] ?? []
            presetCount = presets.count
            setlists = Set(presets.compactMap { ($0["setlist"] as? Int).map { $0 - 1 } }).sorted()
        }

        /// The backups in `folder`, newest first.
        public static func all(in folder: URL) -> [Summary] {
            let items = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            return items.compactMap(Summary.init(directory:))
                .sorted { ($0.created ?? .distantPast, $0.directory.lastPathComponent) > ($1.created ?? .distantPast, $1.directory.lastPathComponent) }
        }
    }
}

/// Reported after each step of a restore.
public struct RestoreProgress: Sendable {
    public enum Phase: Sendable { case checking, writing, renaming }
    public let phase: Phase
    public let done: Int
    public let total: Int
    public let location: PresetLocation?
    /// The preset now stored at `location`: read while checking, written while writing.
    public let preset: PresetBody?
}

/// What a restore did.
public struct RestoreResult: Sendable {
    public let backup: URL
    /// The pedal's presets (in the setlists restored) and setlist names from before the restore.
    public let previous: URL
    public let setlists: [Int]
    public let checked: Int
    public let written: [PresetLocation]
    public let renamed: [(set: Int, name: String)]
    /// Set when the restore stopped early. Presets written before the error stay written.
    public let error: String?
}

/// Puts a backup back on the pedal, one step at a time (so an editor keeps answering between steps):
/// 1. saves what the pedal has now in the setlists being restored (a backup of its own), comparing
///    each preset with the backup's;
/// 2. only once that backup is complete, writes the presets that differ, reading each back;
/// 3. renames setlists whose names differ;
/// 4. switches to the preset playing again if it was rewritten, so the pedal plays the restored
///    version (unsaved edits to it are lost).
public final class RestoreSession: @unchecked Sendable {
    public let backup: SavedBackup
    public let setlists: [Int]
    private let pod: POD
    private let before: BackupSession
    private var previous: [PresetLocation: PresetBody] = [:]
    private var previousNames: [String] = []
    private var toWrite: [PresetLocation] = []
    private var written: [PresetLocation] = []
    private var toRename: [(set: Int, name: String)] = []
    private var renamed: [(set: Int, name: String)] = []
    private var phase = RestoreProgress.Phase.checking
    private var finished = false
    private var failure: String?

    /// - Parameter previousDirectory: where the pedal's current presets are saved first.
    public init(pod: POD, backup: SavedBackup, setlists: [Int], previousDirectory: URL) throws {
        self.pod = pod
        self.backup = backup
        self.setlists = Set(setlists).intersection(backup.setlists).sorted()
        before = try BackupSession(pod: pod, directory: previousDirectory, setlists: self.setlists,
                                   note: "The pedal before restoring \(backup.directory.lastPathComponent)")
    }

    /// Does the next step; nil once the restore is done or has stopped.
    public func step() -> RestoreProgress? {
        guard failure == nil, !finished else { return nil }
        do {
            switch phase {
            case .checking:
                if let read = before.step() {
                    previous[read.location] = read.preset
                    return RestoreProgress(phase: .checking, done: read.done, total: read.total,
                                           location: read.location, preset: read.preset)
                }
                let saved = try before.finish()
                guard saved.isComplete else {
                    failure = "couldn't save the pedal's presets first (\(saved.error ?? "incomplete")), so nothing was written"
                    return nil
                }
                previousNames = saved.setlistNames
                toWrite = backup.differences(from: previous, in: setlists)
                toRename = backup.renames(from: previousNames, in: setlists)
                phase = .writing
                return step()
            case .writing:
                guard written.count < toWrite.count else {
                    phase = .renaming
                    return step()
                }
                let location = toWrite[written.count]
                let body = backup.presets[location]!
                try pod.storeVerified(body, at: location)
                written.append(location)
                return RestoreProgress(phase: .writing, done: written.count, total: toWrite.count,
                                       location: location, preset: body)
            case .renaming:
                guard renamed.count < toRename.count else {
                    try playRestoredVersion()
                    finished = true
                    return nil
                }
                let rename = toRename[renamed.count]
                let stored = try pod.renameSet(rename.set, to: rename.name)
                renamed.append((rename.set, stored))
                return RestoreProgress(phase: .renaming, done: renamed.count, total: toRename.count,
                                       location: nil, preset: nil)
            }
        } catch {
            failure = "\(error)"
            return nil
        }
    }

    /// If the preset playing was rewritten, switches to it again so the pedal plays what was restored.
    private func playRestoredVersion() throws {
        guard !written.isEmpty, let now = try pod.currentLocation(), written.contains(now) else { return }
        try pod.select(now)
    }

    public func finish() -> RestoreResult {
        RestoreResult(backup: backup.directory, previous: before.directory, setlists: setlists,
                      checked: previous.count, written: written, renamed: renamed, error: failure)
    }
}
