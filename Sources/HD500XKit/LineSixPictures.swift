import Foundation

/// Line 6's drawings of the amps, cabs and pedals its models are based on, read from an installed
/// POD HD500X Edit (`Resources/App.imb`). Like the model names, they are never bundled or copied:
/// each picture is read from the editor's file when it is shown.
///
/// `App.imb` layout (big-endian): `"XGIM"`, u32 offset of the index, u32 picture count, the pictures
/// (PNG files back to back), then the index: 20 bytes per picture, u16 kind, u16 id, u32 offset,
/// u32 size, u32 frame count, u32 (always 1).
public struct LineSixPictures: Sendable {
    struct Entry: Equatable, Sendable {
        let offset: UInt64
        let size: Int
        let frames: Int
    }

    let file: URL
    let entries: [UInt16: Entry]

    init(file: URL, entries: [UInt16: Entry]) {
        self.file = file
        self.entries = entries
    }

    /// Reads the index of `App.imb`; the pictures themselves are read when asked for.
    init(file: URL) throws {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        try handle.seek(toOffset: 0)
        let header = [UInt8](try handle.read(upToCount: 12) ?? Data())
        guard header.count == 12, header[0..<4].elementsEqual("XGIM".utf8) else {
            throw LineSixEditorReader.Failure.unreadable("\(file.lastPathComponent) isn't a picture bundle")
        }
        let indexOffset = UInt64(header.u32BE(at: 4))
        guard indexOffset < fileSize else {
            throw LineSixEditorReader.Failure.unreadable("\(file.lastPathComponent): index outside the file")
        }
        try handle.seek(toOffset: indexOffset)
        let index = [UInt8](try handle.readToEnd() ?? Data())
        self.init(file: file, entries: try Self.parseIndex(index, count: Int(header.u32BE(at: 8)), fileSize: fileSize))
    }

    static func parseIndex(_ index: [UInt8], count: Int, fileSize: UInt64) throws -> [UInt16: Entry] {
        guard index.count >= count * 20 else {
            throw LineSixEditorReader.Failure.unreadable("picture index is short")
        }
        var entries: [UInt16: Entry] = [:]
        for k in 0..<count {
            let at = 20 * k
            let id = UInt16(index[at + 2]) << 8 | UInt16(index[at + 3])
            let offset = UInt64(index.u32BE(at: at + 4)), size = Int(index.u32BE(at: at + 8))
            guard size > 0, offset + UInt64(size) <= fileSize else { continue }
            entries[id] = Entry(offset: offset, size: size, frames: max(1, Int(index.u32BE(at: at + 12))))
        }
        return entries
    }

    public var count: Int { entries.count }

    /// The PNG data of picture `id`, or nil if there's no such picture or it can't be read.
    /// Pictures with several frames (stacked top to bottom) are returned whole.
    public func pngData(_ id: UInt16) -> Data? {
        guard let entry = entries[id], let handle = try? FileHandle(forReadingFrom: file) else { return nil }
        defer { try? handle.close() }
        guard (try? handle.seek(toOffset: entry.offset)) != nil,
              let data = try? handle.read(upToCount: entry.size), data.count == entry.size,
              data.starts(with: [0x89, 0x50, 0x4E, 0x47]) else { return nil }
        return data
    }
}
