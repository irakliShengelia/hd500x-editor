import Foundation
import Testing
@testable import HD500XKit

@Suite("Restoring backups")
struct RestoreTests {
    func preset(_ name: String) throws -> PresetBody {
        var body = try PresetBody(bytes: [UInt8](repeating: 0, count: PresetLayout.size))
        body.setName(name)
        return body
    }

    func folder() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("restore-test-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    @Test("A backup folder is read through its index: presets, names, note")
    func readsIndex() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(try preset("Clean").bytes).write(to: dir.appendingPathComponent("s1-1A.bin"))
        try Data(try preset("Lead").bytes).write(to: dir.appendingPathComponent("s8-16D.bin"))
        let index: [String: Any] = [
            "created": "2026-12-12T17:38:07Z", "note": "Before a gig",
            "setlists": ["Hits", "", "", "", "", "", "", "User 3"],
            "presets": [["setlist": 1, "preset": "1A", "file": "s1-1A.bin"],
                        ["setlist": 8, "preset": "16D", "file": "../s8-16D.bin"]], // kept inside the folder
        ]
        try JSONSerialization.data(withJSONObject: index).write(to: dir.appendingPathComponent("index.json"))
        let backup = try SavedBackup(directory: dir)
        #expect(backup.presets.count == 2)
        #expect(backup.presets[PresetLocation(set: 7, preset: 63)!]?.name == "Lead")
        #expect(backup.setlists == [0, 7])
        #expect(backup.setlistNames[0] == "Hits")
        #expect(backup.note == "Before a gig")
        #expect(backup.created != nil)
        let summary = try #require(SavedBackup.Summary(directory: dir))
        #expect(summary.presetCount == 2 && summary.setlists == [0, 7])
    }

    @Test("Without an index, files named like s3-12B.bin are read")
    func readsFiles() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(try preset("Crunch").bytes).write(to: dir.appendingPathComponent("s3-12B.bin"))
        try Data("not a preset".utf8).write(to: dir.appendingPathComponent("notes.txt"))
        let backup = try SavedBackup(directory: dir)
        #expect(backup.presets[PresetLocation(parsing: "3:12B")!]?.name == "Crunch")
        #expect(backup.setlistNames.allSatisfy { $0.isEmpty })
    }

    @Test("Folders without presets, and files of the wrong size, are refused")
    func refusals() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(throws: BackupReadError.noPresets(dir.lastPathComponent)) { try SavedBackup(directory: dir) }
        try Data([1, 2, 3]).write(to: dir.appendingPathComponent("s1-1A.bin"))
        #expect(throws: BackupReadError.wrongSize(file: "s1-1A.bin", size: 3)) { try SavedBackup(directory: dir) }
    }

    @Test("Only presets that differ, in the chosen setlists, are written")
    func differences() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        let a = PresetLocation(set: 0, preset: 0)!, b = PresetLocation(set: 0, preset: 1)!, c = PresetLocation(set: 1, preset: 0)!
        for (location, name) in [(a, "Same"), (b, "New"), (c, "Other")] {
            try Data(try preset(name).bytes).write(to: dir.appendingPathComponent("s\(location.set + 1)-\(location.bankName).bin"))
        }
        let backup = try SavedBackup(directory: dir)
        let pedal = [a: try preset("Same"), b: try preset("Old"), c: try preset("Changed")]
        #expect(backup.differences(from: pedal, in: [0]) == [b])
        #expect(backup.differences(from: pedal, in: [0, 1]) == [b, c])
    }

    @Test("Setlists are renamed only where both names are known and differ")
    func renames() throws {
        let dir = try folder()
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data(try preset("X").bytes).write(to: dir.appendingPathComponent("s1-1A.bin"))
        let index: [String: Any] = ["setlists": ["Hits", "FX Heavy", "", "Cleans"],
                                    "presets": [["setlist": 1, "preset": "1A", "file": "s1-1A.bin"]]]
        try JSONSerialization.data(withJSONObject: index).write(to: dir.appendingPathComponent("index.json"))
        let backup = try SavedBackup(directory: dir)
        let renames = backup.renames(from: ["Sunday Gig", "FX Heavy", "User 2", ""], in: [0, 1, 2, 3])
        #expect(renames.map(\.set) == [0])
        #expect(renames.first?.name == "Hits")
    }
}
