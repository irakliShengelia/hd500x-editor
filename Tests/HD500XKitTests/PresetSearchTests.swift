import Foundation
import Testing
@testable import HD500XKit

@Suite("Preset search")
struct PresetSearchTests {
    func at(_ text: String) -> PresetLocation { PresetLocation(parsing: text)! }

    var names: [PresetLocation: String] {
        [at("1:3D"): "Sunset Song", at("1:4A"): "Hot Crunch", at("3:1A"): "Clean Chorus",
         at("5:2B"): "Crème Brûlée", at("8:16D"): "New Tone"]
    }

    @Test func wordsMatchInAnyOrderIgnoringCaseAndAccents() {
        #expect(PresetSearch.matches("song", names: names) == [at("1:3D")])
        #expect(PresetSearch.matches("chorus clean", names: names) == [at("3:1A")])
        #expect(PresetSearch.matches("creme brulee", names: names) == [at("5:2B")])
        #expect(PresetSearch.matches("crunch song", names: names).isEmpty)   // every word must match
        #expect(PresetSearch.matches("  ", names: names).isEmpty)
    }

    @Test func placesMatchToo() {
        // "3D" is a place in every setlist; "1:3D" is one preset.
        #expect(PresetSearch.matches("3D", names: names).count == PresetLocation.setCount)
        #expect(PresetSearch.matches("1:3d", names: names) == [at("1:3D")])
        #expect(PresetSearch.matches("3D song", names: names) == [at("1:3D")])
    }

    @Test func resultsAreInSetlistOrder() {
        let found = PresetSearch.matches("n", names: names)
        #expect(found == found.sorted { ($0.set, $0.preset) < ($1.set, $1.preset) })
        #expect(found == [at("1:3D"), at("1:4A"), at("3:1A"), at("8:16D")])
    }

    @Test func highlightsEveryOccurrence() {
        let name = "Clean Chorus clean"
        let ranges = PresetSearch.highlights(of: "CLEAN", in: name)
        #expect(ranges.map { String(name[$0]) } == ["Clean", "clean"])
        #expect(PresetSearch.highlights(of: "brulee", in: "Crème Brûlée").map { String("Crème Brûlée"[$0]) } == ["Brûlée"])
    }

    @Test func cacheRoundTripsAndSkipsBadKeys() throws {
        var cache = PresetNameCache()
        cache[at("1:3D")] = "Sunset Song"
        cache[at("8:16D")] = "New Tone"
        let back = try PresetNameCache(json: try cache.json())
        #expect(back == cache)
        let odd = try PresetNameCache(json: Data(#"{"1:3D": "A", "9:1A": "B", "x": "C"}"#.utf8))
        #expect(odd.names == [at("1:3D"): "A"])
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("names-\(UUID()).json")
        try cache.save(to: url)
        #expect(PresetNameCache.load(from: url) == cache)
        try? FileManager.default.removeItem(at: url)
        #expect(PresetNameCache.load(from: url).names.isEmpty)
    }
}
