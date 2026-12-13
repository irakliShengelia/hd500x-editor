import Testing
@testable import HD500XKit

@Suite("Setlist names")
struct SetlistNameTests {
    @Test("Names are stored as 16 bytes padded with spaces, as the pedal keeps them")
    func padding() {
        // "User 3" exactly as the pedal returned it.
        let pedal: [UInt8] = [0x55, 0x73, 0x65, 0x72, 0x20, 0x33] + [UInt8](repeating: 0x20, count: 10)
        #expect(SetlistName.bytes("User 3") == pedal)
        #expect(SetlistName.text(of: pedal) == "User 3")
    }

    @Test("Long, padded and non-ASCII names are made storable")
    func storable() {
        #expect(SetlistName.storable("  Sunday Gig  ") == "Sunday Gig")
        #expect(SetlistName.storable("A very long setlist name") == "A very long setl")
        #expect(SetlistName.storable("Café") == "Caf?")
        #expect(SetlistName.bytes("A very long setlist name").count == SetlistName.length)
    }

    @Test("Names end at the first zero byte")
    func zeroTerminated() {
        let bytes: [UInt8] = Array("Gig".utf8) + [0, 0x41] + [UInt8](repeating: 0, count: 11)
        #expect(SetlistName.text(of: bytes) == "Gig")
    }

    @Test("The rename message is the set number, then the 16 name bytes")
    func message() {
        let message = Message.request(.renameSet, [7], body: SetlistName.bytes("Gig"))
        #expect(message.command == .renameSet)
        #expect(message.payloadWordCount == 5)
        #expect(message.word(0) == 7)
        #expect(Array(message.payload.dropFirst(4)) == SetlistName.bytes("Gig"))
    }
}
