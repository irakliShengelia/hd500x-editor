import Foundation

/// Preset names seen on the pedal, kept between launches so presets can be found by name before
/// their setlists are read again. Saved as JSON: `{"1:3D": "Sunset Song", …}`.
public struct PresetNameCache: Equatable, Sendable {
    public private(set) var names: [PresetLocation: String]

    public init(names: [PresetLocation: String] = [:]) {
        self.names = names
    }

    public subscript(location: PresetLocation) -> String? {
        get { names[location] }
        set { names[location] = newValue }
    }

    /// Reads a saved cache; entries it doesn't understand are skipped.
    public init(json: Data) throws {
        let raw = try JSONDecoder().decode([String: String].self, from: json)
        names = [:]
        for (key, name) in raw {
            if let location = PresetLocation(parsing: key) { names[location] = name }
        }
    }

    public func json() throws -> Data {
        let raw = Dictionary(uniqueKeysWithValues: names.map { ("\($0.key.set + 1):\($0.key.bankName)", $0.value) })
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(raw)
    }

    /// An empty cache if there's no file yet or it can't be read.
    public static func load(from url: URL) -> PresetNameCache {
        (try? Data(contentsOf: url)).flatMap { try? PresetNameCache(json: $0) } ?? PresetNameCache()
    }

    public func save(to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try json().write(to: url, options: .atomic)
    }
}

/// Finding presets by name.
public enum PresetSearch {
    /// Presets whose name holds every word of `query` (in any order, ignoring case and accents), or
    /// whose place is one of the words ("3D", "1:3D"). In setlist order.
    public static func matches(_ query: String, names: [PresetLocation: String]) -> [PresetLocation] {
        let words = query.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !words.isEmpty else { return [] }
        var found: [PresetLocation] = []
        for set in 0..<PresetLocation.setCount {
            for preset in 0..<PresetLocation.presetsPerSet {
                guard let location = PresetLocation(set: set, preset: preset) else { continue }
                let name = names[location] ?? ""
                let place = ["\(location.bankName)", "\(set + 1):\(location.bankName)"]
                let all = words.allSatisfy { word in
                    name.localizedStandardContains(word)
                        || place.contains { $0.caseInsensitiveCompare(word) == .orderedSame }
                }
                if all { found.append(location) }
            }
        }
        return found
    }

    /// Where the words of `query` occur in `name`, for highlighting.
    public static func highlights(of query: String, in name: String) -> [Range<String.Index>] {
        var ranges: [Range<String.Index>] = []
        for word in query.split(whereSeparator: \.isWhitespace) {
            var start = name.startIndex
            while start < name.endIndex,
                  let range = name.range(of: word, options: [.caseInsensitive, .diacriticInsensitive],
                                         range: start..<name.endIndex) {
                ranges.append(range)
                start = range.upperBound
            }
        }
        return ranges.sorted { $0.lowerBound < $1.lowerBound }
    }
}
