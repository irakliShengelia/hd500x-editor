import Foundation
import Testing
@testable import HD500XKit

/// Messages captured from a real POD HD500X while its knobs, switches and pedal were used.
@Suite("Pedal events (captured from an HD500X)")
struct EventTests {
    func msg(_ hex: String) -> Message {
        let bytes = hex.split(separator: " ").map { UInt8($0, radix: 16)! }
        return try! Message(bytes: bytes)
    }

    @Test func pushesAndRepliesAreTellApart() {
        let push = msg("04 00 0A 08 00 40 00 13 00 00 00 00 0A 00 00 00 01 00 00 00")
        let reply = msg("04 00 0A 08 01 40 00 22 00 00 00 00 02 00 00 00 B8 01 00 00")
        #expect(push.isFromPedal && reply.isFromPedal)
        #expect(!push.isReply)
        #expect(reply.isReply)
        #expect(!Message.request(.globalRead, [2]).isReply) // our own request is not from the pedal
    }

    @Test func panelKnob() {
        let e = PODEvent(msg("06 00 0A 08 00 40 00 2D 00 00 00 00 00 00 00 00 01 00 00 00 00 00 10 3F CB 2F 7C 3E"))
        guard case let .parameterChanged(field, slot, item, id, value) = e else { Issue.record("\(e)"); return }
        #expect(field == .value)
        #expect(slot == .ampA && item == 0)
        #expect(id == 0x3F10_0000)
        #expect(abs(value - 0.246) < 0.001)
    }

    @Test func footswitchBypass() {
        #expect(PODEvent(msg("04 00 0A 08 00 40 00 13 00 00 00 00 0A 00 00 00 01 00 00 00"))
            == .bypassChanged(slot: .fx(7), item: 10, on: true))
        #expect(PODEvent(msg("04 00 0A 08 00 40 00 13 00 00 00 00 03 00 00 00 00 00 00 00"))
            == .bypassChanged(slot: .cabB, item: 3, on: false))
    }

    @Test func cabModelChange() {
        #expect(PODEvent(msg("04 00 0A 08 00 40 00 11 00 00 00 00 01 00 00 00 0A 00 07 01"))
            == .modelChanged(slot: .cabA, item: 1, modelType: 0x0107_000A))
    }

    @Test func expressionPedal() {
        #expect(PODEvent(msg("04 00 0A 08 00 40 00 35 00 00 00 00 02 00 00 00 CD CC CC 3E"))
            == .expressionPedal(pedal: 2, position: 0.4))
        // Positions come in 1/255 steps: 0x3F5CDCDD = 220/255
        let e = PODEvent(msg("04 00 0A 08 00 40 00 35 00 00 00 00 02 00 00 00 DD DC 5C 3F"))
        guard case let .expressionPedal(_, position) = e else { Issue.record("\(e)"); return }
        #expect(abs(position * 255 - 220) < 0.001)
    }

    @Test func presetSettings() {
        #expect(PODEvent(msg("05 00 0A 08 00 40 00 16 00 00 00 00 01 00 00 00 5E 00 00 00 00 00 00 3F"))
            == .presetSettingChanged(settingID: 0x5E, isFloat: true, raw: Float(0.5).bitPattern))
        #expect(PODEvent(msg("05 00 0A 08 00 40 00 16 00 00 00 00 00 00 00 00 35 00 00 00 00 00 00 00"))
            == .presetSettingChanged(settingID: 0x35, isFloat: false, raw: 0))
    }

    /// Changing preset on the pedal: 0x23, then 0x2C [setlist], then 0x27 [preset], then the whole preset.
    @Test func presetChangeSequence() {
        #expect(PODEvent(msg("01 00 0A 08 00 40 00 23")) == .presetChangeStarted)
        #expect(PODEvent(msg("02 00 0A 08 00 40 00 2C 00 00 00 00")) == .setlistSelected(0))
        let selected = PODEvent(msg("02 00 0A 08 00 40 00 27 13 00 00 00"))
        #expect(selected == .presetSelected(19))
        #expect(selected.description == "preset 5D selected")

        var body = [UInt8](repeating: 0, count: PresetLayout.size)
        for (i, c) in "Heavy Chords    ".utf8.enumerated() { body[i] = c }
        let push = try! Message(bytes: [0x01, 0x04, 0x0A, 0x08, 0x00, 0x40, 0x00, 0x01] + body)
        guard case let .presetLoaded(preset) = PODEvent(push) else { Issue.record("not decoded"); return }
        #expect(preset.name == "Heavy Chords")
        #expect(!push.isReply) // so it can never be taken as the answer to a preset read
    }
}
