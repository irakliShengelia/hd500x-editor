import Foundation

/// What a backup saved.
public struct BackupResult: Sendable {
    public let directory: URL
    public let presetCount: Int
    /// How many presets the backup was to save (512 for the whole pedal).
    public let expectedCount: Int
    /// By setlist; "" for setlists the backup doesn't cover.
    public let setlistNames: [String]
    /// Set when the backup stopped early; the files saved before the error are kept.
    public let error: String?

    public var isComplete: Bool { error == nil && presetCount == expectedCount }
}

/// Reported after each preset a backup reads.
public struct BackupProgress: Sendable {
    public let done: Int
    public let total: Int
    public let location: PresetLocation
    public let preset: PresetBody
}

/// A backup taken one preset at a time, so other work can reach the pedal between reads (an
/// editor keeps answering knob turns). Use it from one thread or serial queue at a time.
public final class BackupSession: @unchecked Sendable {
    public static let total = PresetLocation.setCount * PresetLocation.presetsPerSet
    public let directory: URL
    /// The presets to save, in order.
    public let locations: [PresetLocation]
    public var total: Int { locations.count }
    private let pod: POD
    private let note: String?
    private var next = 0
    private var index: [[String: Any]] = []
    private var setNames = [String](repeating: "", count: PresetLocation.setCount)
    private var failure: String?

    /// Creates the folder and saves the edit buffer.
    /// - Parameters:
    ///   - setlists: 0-based setlists to save (all 8 by default).
    ///   - note: kept in `index.json` (e.g. what the backup was taken before).
    public init(pod: POD, directory: URL, setlists: [Int] = Array(0..<PresetLocation.setCount), note: String? = nil) throws {
        self.pod = pod
        self.directory = directory
        self.note = note
        locations = Set(setlists).sorted().flatMap { set in
            (0..<PresetLocation.presetsPerSet).compactMap { PresetLocation(set: set, preset: $0) }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        do {
            let edit = try pod.readEditBuffer()
            try Data(edit.bytes).write(to: directory.appendingPathComponent("editbuffer.bin"))
        } catch {
            failure = "\(error)"
        }
    }

    /// Reads and saves the next preset. Nil once every preset is saved or a read failed.
    public func step() -> BackupProgress? {
        guard failure == nil, next < locations.count else { return nil }
        let location = locations[next]
        do {
            if location.preset == 0 { setNames[location.set] = (try? pod.readSetName(location.set)) ?? "" }
            let body = try pod.readPreset(at: location)
            let file = "s\(location.set + 1)-\(location.bankName).bin"
            try Data(body.bytes).write(to: directory.appendingPathComponent(file))
            index.append(["setlist": location.set + 1, "preset": location.bankName, "name": body.name, "file": file])
            next += 1
            return BackupProgress(done: index.count, total: locations.count, location: location, preset: body)
        } catch {
            failure = "\(error)"
            return nil
        }
    }

    /// Writes `index.json` for what was saved.
    public func finish() throws -> BackupResult {
        var manifest: [String: Any] = [
            "model": "\(pod.model)",
            "created": ISO8601DateFormatter().string(from: Date()),
            "setlists": setNames,
            "presets": index,
        ]
        if let note { manifest["note"] = note }
        let json = try JSONSerialization.data(withJSONObject: manifest, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: directory.appendingPathComponent("index.json"))
        return BackupResult(directory: directory, presetCount: index.count, expectedCount: locations.count,
                            setlistNames: setNames, error: failure)
    }
}

extension POD {
    /// Reads every stored preset (8 setlists × 64) plus the edit buffer and saves them as raw
    /// 4096-byte bodies, with an `index.json` listing names. Read-only on the pedal; takes ~30 s.
    ///
    /// - Parameter progress: called (on the calling thread) after each preset is saved.
    public func backup(to directory: URL, progress: ((BackupProgress) -> Void)? = nil) throws -> BackupResult {
        let session = try BackupSession(pod: self, directory: directory)
        while let done = session.step() { progress?(done) }
        return try session.finish()
    }
}
