import Testing
@testable import HD500XKit

@Suite("Tempo")
struct TempoTests {
    func blank() throws -> PresetBody { try PresetBody(bytes: [UInt8](repeating: 0, count: PresetLayout.size)) }

    @Test("Two taps half a second apart make 120 BPM")
    func twoTaps() {
        var taps = TapTempo()
        #expect(taps.tap(at: 10) == nil)
        #expect(taps.tap(at: 10.5) == 120)
    }

    @Test("The last few gaps are averaged, to the nearest 0.1 BPM")
    func averaging() {
        var taps = TapTempo()
        var bpm: Float?
        for time in [0, 0.62, 1.24, 1.86, 2.48, 3.10] { bpm = taps.tap(at: time) }
        #expect(bpm == 96.8) // 60 / 0.62
        #expect(taps.taps.count == TapTempo.gapsAveraged + 1)
    }

    @Test("A pause of more than 2.5 s starts again")
    func pause() {
        var taps = TapTempo()
        _ = taps.tap(at: 0)
        _ = taps.tap(at: 0.5)
        #expect(taps.tap(at: 4) == nil)
        #expect(taps.tap(at: 5) == 60)
    }

    @Test("Tempos stay within the pedal's 30–240 BPM")
    func clamping() {
        var taps = TapTempo()
        _ = taps.tap(at: 0)
        #expect(taps.tap(at: 0.1) == 240)
        #expect(Tempo.clamped(12) == 30)
    }

    @Test("Whole tempos show without a decimal")
    func text() {
        #expect(Tempo.text(120) == "120")
        #expect(Tempo.text(120.009) == "120")
        #expect(Tempo.text(96.5) == "96.5")
    }

    @Test("The tempo is kept at 0xD58 as a float, and a pushed tempo is mirrored")
    func body() throws {
        var body = try blank()
        body.setTempo(100)
        #expect(body.tempo == 100)
        #expect(Array(body.bytes[0xD58..<0xD5C]) == [0x00, 0x00, 0xC8, 0x42])
        let event = PODEvent.presetSettingChanged(settingID: Tempo.settingID, isFloat: true, raw: Float(96.5).bitPattern)
        #expect(LiveValue.replaced(by: event, in: body) == .tempo(100))
        #expect(body.apply(event) == .applied)
        #expect(body.tempo == 96.5)
    }

    @Test("Undoing a tempo change puts the old tempo back")
    func undo() throws {
        var body = try blank()
        body.setTempo(120)
        let before = LiveValue.tempo(body.tempo)
        body.setTempo(90)
        before.apply(to: &body)
        #expect(body.tempo == 120)
        #expect(LiveValue.tempo(0).current(in: body) == .tempo(120))
    }
}
