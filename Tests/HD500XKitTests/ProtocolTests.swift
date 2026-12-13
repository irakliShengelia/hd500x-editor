import Foundation
import Testing
@testable import HD500XKit

@Suite("Message encoding")
struct MessageTests {
    @Test func editBufferQueryMatchesDocumentedBytes() {
        let m = Message.request(.presetQuery, [Message.editBuffer])
        #expect(m.hex == "02 00 0A 40 01 08 00 00 FF FF FF FF")
        #expect(Framing.packets(for: m) == [[0x0C, 0x00, 0x01, 0x00] + m.bytes])
    }

    /// lpedit-lib was reverse-engineered independently (from ALSA hwdep traffic); its message table
    /// lists the minimum size of each message. Our encoder must produce exactly those sizes.
    @Test(arguments: [
        (Command.presetQuery, [UInt32(0)], 0, 12),
        (Command.globalRead, [0], 0, 12),                       // StatusQuery
        (Command.modelChange, [0, 4, 0x1234], 0, 20),           // TypeChange
        (Command.bypass, [0, 4, 1], 0, 20),                     // ActiveChange
        (Command.presetSetting, [0, 1, 0x17, 0], 0, 24),        // SetupChange
        (Command.paramValue, [0, 4, 1, 0x3F10_0001, 0], 0, 28), // ParameterChange
        (Command.presetSet, [0], 4096, 4108),                   // PresetSet
    ])
    func sizesAgreeWithLpedit(command: Command, words: [UInt32], bodySize: Int, expected: Int) {
        let m = Message.request(command, words, body: [UInt8](repeating: 0, count: bodySize))
        #expect(m.bytes.count == expected)
        #expect(Message.declaredLength(m.bytes) == expected)
        // lpedit decodes the command as little-endian u16 at bytes 6…7, i.e. cmd << 8.
        #expect(m.bytes.u16LE(at: 6) == UInt16(command.rawValue) << 8)
    }

    /// lpedit's `messageWrite` constant is bytes 2…5 of every request.
    @Test func addressBytesAgreeWithLpedit() {
        let m = Message.request(.globalRead, [8])
        #expect(m.bytes.u32LE(at: 2) == 134_299_658)
        #expect(!m.isFromPedal)
    }

    @Test func rejectsInconsistentLengths() {
        #expect(throws: MessageError.tooShort(4)) { try Message(bytes: [1, 0, 0x0A, 0x40]) }
        var bytes = Message.request(.globalRead, [8]).bytes
        bytes[0] = 5
        #expect(throws: MessageError.lengthMismatch(declared: 24, actual: 12)) { try Message(bytes: bytes) }
    }

    @Test func payloadAccessors() {
        let value: Float = 0.75
        let m = Message.request(.paramValue, [0, 5, 1, 0x3F10_0003, value.bitPattern])
        #expect(m.command == .paramValue)
        #expect(m.payloadWordCount == 5)
        #expect(m.word(1) == 5)
        #expect(m.word(3) == 0x3F10_0003)
        #expect(m.float(4) == 0.75)
    }
}

@Suite("Packet framing")
struct FramingTests {
    func presetLoad(fill: UInt8 = 0xAB) -> Message {
        Message.request(.presetLoad, [], body: [UInt8](repeating: fill, count: 4096))
    }

    @Test func splitsIntoSixtyBytePackets() {
        let m = Message.request(.presetSet, [Message.editBuffer], body: [UInt8](repeating: 1, count: 4096))
        let packets = Framing.packets(for: m)
        #expect(packets.count == 69)                          // ceil(4108 / 60)
        #expect(packets.first!.prefix(4) == [60, 0, 1, 0])
        #expect(packets[1].prefix(4) == [60, 0, 4, 0])
        #expect(packets.last!.prefix(4) == [28, 0, 4, 0])     // 4108 - 68 * 60
        #expect(packets.flatMap { $0.dropFirst(4) } == m.bytes)
    }

    @Test(arguments: [60, 252])
    func reassemblesAnyPacketSize(chunk: Int) {
        let m = presetLoad()
        var r = Reassembler()
        var out: [Message] = []
        for packet in Framing.packets(for: m, chunkSize: chunk) { out += r.feed(packet) }
        #expect(out == [m])
        #expect(r.droppedBytes == 0)
        #expect(!r.isMidMessage)
    }

    @Test func handlesSeveralPacketsInOneTransfer() {
        let a = Message.request(.globalValue, [0, 8, 12])
        let b = Message.request(.presetChange, [3])
        var r = Reassembler()
        let transfer = Array(Framing.packets(for: a).joined()) + Array(Framing.packets(for: b).joined())
        #expect(r.feed(transfer) == [a, b])
    }

    @Test func ignoresPaddingAfterAPacket() {
        let m = Message.request(.globalValue, [0, 9, 2])
        var r = Reassembler()
        let padded = Framing.packets(for: m)[0] + [UInt8](repeating: 0xEE, count: 64 - 4 - m.bytes.count)
        #expect(r.feed(padded) == [m])
    }

    @Test func dropsOrphanContinuationAndRestartsOnNewMessage() {
        let big = presetLoad()
        let small = Message.request(.globalValue, [0, 8, 1])
        let bigPackets = Framing.packets(for: big)
        var r = Reassembler()
        #expect(r.feed(bigPackets[1]).isEmpty)                 // continuation with no start
        #expect(r.droppedBytes == 60)
        #expect(r.feed(bigPackets[0]).isEmpty)                 // start of the big one…
        #expect(r.feed(Framing.packets(for: small)[0]) == [small]) // …abandoned for a new message
        #expect(r.droppedBytes == 120)
    }
}

@Suite("Preset body")
struct PresetTests {
    func makeBody() -> [UInt8] {
        var b = [UInt8](repeating: 0, count: PresetLayout.size)
        for (i, c) in "Clean Sweep".utf8.enumerated() { b[i] = c }
        func put32(_ v: UInt32, _ o: Int) { for k in 0..<4 { b[o + k] = UInt8(v >> (8 * UInt32(k)) & 0xFF) } }
        for index in 0..<PresetLayout.blockCount {
            put32(index < 4 ? PresetLayout.emptyAmpOrCab : PresetLayout.emptyFX, PresetLayout.blocks + index * 0x100)
        }
        // Amp A: model 0x00050001, active, path A pre, position 3, FS2, one parameter on EXP 1
        let amp = PresetLayout.blocks
        put32(0x0005_0001, amp)
        b[amp + 4] = 3
        b[amp + 6] = 1
        b[amp + 8] = 1
        b[amp + 11] = 1
        b[amp + 12] = 2
        put32(0x3F10_0002, amp + 16)
        put32(Float(0.5).bitPattern, amp + 20)
        put32(Float(0.1).bitPattern, amp + 24)
        put32(Float(0.9).bitPattern, amp + 28)
        b[amp + 32] = 1
        // FX 3 (body index 6): bypassed delay after the mixer
        let fx3 = PresetLayout.blocks + 6 * 0x100
        put32(0x0203_0007, fx3)
        b[fx3 + 6] = 5
        b[fx3 + 11] = 1
        put32(Float(120).bitPattern, PresetLayout.tempo)
        b[PresetLayout.input1Source] = 2
        return b
    }

    @Test func decodesNameTempoAndBlocks() throws {
        let body = try PresetBody(bytes: makeBody())
        #expect(body.name == "Clean Sweep")
        #expect(body.tempo == 120)
        #expect(body.input1Source == 2)
        let blocks = body.blocks
        #expect(blocks.count == 12)
        #expect(blocks.map(\.slot) == BlockSlot.bodyOrder)
        #expect(blocks.filter { !$0.isEmpty }.map(\.slot) == [.ampA, .fx(3)])

        let amp = blocks[0]
        #expect(amp.modelType == 0x0005_0001)
        #expect(amp.isActive && amp.holdsModel)
        #expect(amp.lane == .pathAPre)
        #expect(amp.position == 3)
        #expect(amp.footswitch == 2)
        #expect(amp.parameters == [Parameter(id: 0x3F10_0002, rawValue: Float(0.5).bitPattern, heel: 0.1, toe: 0.9, controller: 1)])
        #expect(amp.parameters[0].value == 0.5)
        #expect(!amp.parameters[0].isInteger)

        let fx3 = blocks[6]
        #expect(fx3.slot == .fx(3))
        #expect(!fx3.isActive)
        #expect(fx3.lane == .postMixer)
    }

    /// Seen on a real HD500X: ids 0x3F0018nn store signed integers (e.g. -1 as 0xFFFFFFFF).
    @Test func integerParameters() {
        let p = Parameter(id: 0x3F00_1802, rawValue: 0xFFFF_FFFF, heel: 0, toe: 0, controller: 0)
        #expect(p.isInteger)
        #expect(p.intValue == -1)
        #expect(!Parameter(id: 0x3F01_0001, rawValue: 0x3F80_0000, heel: 0, toe: 0, controller: 0).isInteger)
    }

    /// Seen on a real HD500X: amp and cab blocks report lanes 7 (path A) and 8 (path B).
    @Test func ampAndCabLanes() {
        #expect(Lane(rawValue: 7) == .pathAAmp)
        #expect(Lane(rawValue: 8) == .pathBAmp)
        #expect(Lane(rawValue: 6) == nil)
    }

    @Test func rejectsWrongSize() {
        #expect(throws: PresetError.wrongSize(10)) { try PresetBody(bytes: [UInt8](repeating: 0, count: 10)) }
    }

    @Test func wireItemsUseADifferentOrderThanTheBody() {
        #expect(BlockSlot.bodyOrder.map(\.wireItem) == [0, 2, 1, 3, 4, 5, 6, 7, 8, 9, 10, 11])
        for slot in BlockSlot.bodyOrder { #expect(BlockSlot(wireItem: slot.wireItem) == slot) }
    }

    @Test func parsesLocations() {
        #expect(PresetLocation(parsing: "1:1A") == PresetLocation(set: 0, preset: 0))
        #expect(PresetLocation(parsing: "3:12b") == PresetLocation(set: 2, preset: 45))
        #expect(PresetLocation(parsing: "8:16D") == PresetLocation(set: 7, preset: 63))
        #expect(PresetLocation(parsing: "2:10") == PresetLocation(set: 1, preset: 10))
        #expect(PresetLocation(parsing: "9:1A") == nil)
        #expect(PresetLocation(parsing: "1:17A") == nil)
        #expect(PresetLocation(parsing: "1A") == nil)
        #expect(PresetLocation(set: 2, preset: 45)?.wireValue == 0x0002_002D)
        #expect(PresetLocation(set: 2, preset: 45)?.bankName == "12B")
    }
}
