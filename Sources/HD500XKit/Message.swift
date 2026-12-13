import Foundation

// Wire format of the POD HD500/HD500X editor protocol (USB interface 1, bulk endpoints 0x01/0x81).
//
// Every message is a whole number of little-endian 32-bit words:
//
//   word0  = (totalWords - 1) | 0x000A0000 | (0x40 << 24)       0x40 = pedal address
//   word1  = (command << 24) | (0x08 << 8) | 0x01                0x08 = editor address, 0x01 = client number
//   word2… = payload words   (+ a 4096-byte preset body for PresetSet)
//
// Byte view of a request:  [len lo][len hi][0x0A][0x40] [0x01][0x08][0x00][cmd]
// Replies swap the address bytes (byte 3 = 0x08, byte 5 = 0x40). The command is always byte 7.
//
// Sources: docs/protocol.md of github.com/linepix-idev/hd500-editor (MIT), cross-checked against the
// independent message table in github.com/StarAurryon/lpedit-lib (message sizes and command bytes agree).

/// Command byte (byte 7 of every message).
public enum Command: UInt8, CaseIterable, Sendable {
    /// → u32 location: `(set << 16) | preset`, or `0xFFFFFFFF` for the edit buffer. Reply: `.presetLoad`.
    case presetQuery = 0x00
    /// ← 4096-byte preset body (4104 bytes in total).
    case presetLoad = 0x01
    /// → u32 destination + 4096-byte body. `(set << 16) | preset` writes flash; `0xFFFFFFFF` replaces
    /// only the edit buffer. Reply: `.presetSetAck`. **Writes to the pedal.**
    case presetSet = 0x02
    /// ← u32 status: 0 = done. Line 6's editor waits up to 2 s for it and tries 5 times.
    case presetSetAck = 0x03
    /// ↔ `0, item, modelType`
    case modelChange = 0x11
    /// ↔ `0, item, on`
    case bypass = 0x13
    /// ↔ `0, item, note`: a block's TEMPO SYNC (id 0x3F200000, block byte 9): 0 off, 2–20 a note value.
    case tempoSync = 0x14
    /// ↔ `0, valueType, settingID, value` (valueType 0 = int, 1 = float)
    case presetSetting = 0x16
    /// → `0, id, value`. id 8 = select preset, id 9 = select set.
    case globalWrite = 0x20
    /// → `id`. Reply: `.globalValue`.
    case globalRead = 0x21
    /// ← `0, id, value`
    case globalValue = 0x22
    /// ← preset changed (header only)
    case presetChangeAlert = 0x23
    /// ← preset selected
    case presetChange = 0x27
    /// → set number. Reply: `.setName`.
    case setNameQuery = 0x28
    case setName = 0x29
    /// → `set, name[16]`. **Writes to the pedal.**
    case renameSet = 0x2A
    case renameSetAck = 0x2B
    /// ← set changed
    case setChange = 0x2C
    /// ↔ `0, item, valueType, paramID, f32`
    case paramValue = 0x2D
    /// ↔ expression heel value, same layout as `.paramValue`
    case paramHeel = 0x2E
    /// ↔ expression toe value, same layout as `.paramValue`
    case paramToe = 0x2F
    /// → `0, item, 0, paramID, controller`: which expression pedal a knob follows (0 none, 1 EXP 1,
    /// 2 EXP 2). What Line 6's editor sends from `SetP18ModelParamControllerAssignment`.
    case paramController = 0x30
    /// ↔ `0, item, note`: Stereo Delay's SYNC RIGHT (id 0x3F200030, block byte 10).
    case syncRight = 0x31
    /// ↔ `0, item, footswitch`: which footswitch turns a block on and off (id 0x3F200018, block
    /// byte 12): 0 none, 1–8 FS1–FS8, 9 the EXP toe switch.
    case footswitchAssign = 0x32
    /// ← expression pedal moved: `0, pedal, f32 position` (position in 1/255 steps).
    /// Observed on an HD500X; not in the published docs.
    case expressionPedal = 0x35
    /// ← preset saved from the pedal's own panel (HD500X)
    case presetSavedOnPedal = 0x36
}

public enum MessageError: Error, Equatable, CustomStringConvertible {
    case tooShort(Int)
    case notWordAligned(Int)
    case lengthMismatch(declared: Int, actual: Int)

    public var description: String {
        switch self {
        case .tooShort(let n): return "message too short (\(n) bytes)"
        case .notWordAligned(let n): return "message length \(n) is not a multiple of 4"
        case .lengthMismatch(let d, let a): return "header declares \(d) bytes, got \(a)"
        }
    }
}

/// One complete protocol message (header + payload), as raw bytes.
public struct Message: Equatable, Sendable, CustomStringConvertible {
    public static let headerSize = 8
    public static let pedalAddress: UInt8 = 0x40
    public static let editorAddress: UInt8 = 0x08
    public static let clientNumber: UInt8 = 0x01
    /// `location` value meaning "the edit buffer" (the sound currently loaded on the pedal).
    public static let editBuffer: UInt32 = 0xFFFF_FFFF

    public let bytes: [UInt8]

    /// Wraps received bytes, checking that they form exactly one message.
    public init(bytes: [UInt8]) throws {
        guard bytes.count >= Message.headerSize else { throw MessageError.tooShort(bytes.count) }
        guard bytes.count % 4 == 0 else { throw MessageError.notWordAligned(bytes.count) }
        let declared = Message.declaredLength(bytes)!
        guard declared == bytes.count else {
            throw MessageError.lengthMismatch(declared: declared, actual: bytes.count)
        }
        self.bytes = bytes
    }

    /// Builds an editor → pedal message.
    public static func request(_ command: Command, _ words: [UInt32] = [], body: [UInt8] = []) -> Message {
        precondition(body.count % 4 == 0, "body must be whole words")
        let totalWords = 2 + words.count + body.count / 4
        var out: [UInt8] = []
        out.reserveCapacity(totalWords * 4)
        out.appendLE(UInt32(totalWords - 1) & 0xFFFF | 0x000A_0000 | UInt32(pedalAddress) << 24)
        out.appendLE(UInt32(command.rawValue) << 24 | UInt32(editorAddress) << 8 | UInt32(clientNumber))
        for w in words { out.appendLE(w) }
        out += body
        // Built from a consistent header, so this cannot fail.
        return try! Message(bytes: out)
    }

    /// Total message length announced by the first two bytes, or nil if fewer than 2 bytes are available.
    public static func declaredLength<C: Collection>(_ prefix: C) -> Int? where C.Element == UInt8, C.Index == Int {
        guard prefix.count >= 2 else { return nil }
        let start = prefix.startIndex
        let words = Int(prefix[start]) | Int(prefix[start + 1]) << 8
        return (words + 1) * 4
    }

    public var commandByte: UInt8 { bytes[7] }
    public var command: Command? { Command(rawValue: commandByte) }
    /// True for messages addressed pedal → editor (address bytes swapped relative to a request).
    public var isFromPedal: Bool { bytes[3] == Message.editorAddress && bytes[5] == Message.pedalAddress }
    /// Byte 4: our client number (1) on requests and their replies, 0 on changes the pedal pushes.
    public var client: UInt8 { bytes[4] }
    /// A reply to one of our requests (as opposed to something the pedal pushed on its own).
    public var isReply: Bool { isFromPedal && client == Message.clientNumber }

    /// Number of 32-bit words after the 8-byte header.
    public var payloadWordCount: Int { (bytes.count - Message.headerSize) / 4 }
    /// Payload word `index` (0 = the first word after the header).
    public func word(_ index: Int) -> UInt32 { bytes.u32LE(at: Message.headerSize + index * 4) }
    /// Payload word `index` reinterpreted as an IEEE-754 float.
    public func float(_ index: Int) -> Float { Float(bitPattern: word(index)) }
    /// Everything after the header.
    public var payload: ArraySlice<UInt8> { bytes[Message.headerSize...] }

    public var hex: String { bytes.hexString }

    public var description: String {
        let name = command.map { "\($0)" } ?? String(format: "cmd 0x%02X", commandByte)
        return "\(name) [\(bytes.count) B] \(bytes.prefix(32).hexString)\(bytes.count > 32 ? " …" : "")"
    }
}

/// Splits messages into USB packets: `[n][0][t][0]` + up to 60 data bytes,
/// t = 1 for the first packet of a message and 4 for continuations, n = data bytes in this packet.
public enum Framing {
    /// Data bytes per outgoing packet. The HD500 silently drops large messages sent in bigger chunks.
    public static let maxChunk = 60
    public static let firstPacket: UInt8 = 1
    public static let continuationPacket: UInt8 = 4

    public static func packets(for message: Message, chunkSize: Int = maxChunk) -> [[UInt8]] {
        precondition((1...255).contains(chunkSize))
        var packets: [[UInt8]] = []
        var offset = 0
        while offset < message.bytes.count {
            let end = min(offset + chunkSize, message.bytes.count)
            let type = offset == 0 ? firstPacket : continuationPacket
            packets.append([UInt8(end - offset), 0, type, 0] + message.bytes[offset..<end])
            offset = end
        }
        return packets
    }
}

/// Rebuilds messages from incoming USB transfers. The pedal may use larger packets than 64 bytes
/// (the HD500X can announce a bigger endpoint size), so nothing here assumes a packet size.
public struct Reassembler {
    private var buffer: [UInt8] = []
    /// Bytes thrown away because they could not be attached to a message (for diagnostics).
    public private(set) var droppedBytes = 0

    public init() {}

    /// True while part of a message has been received and the rest is still expected.
    public var isMidMessage: Bool { !buffer.isEmpty }

    /// Discards a partial message (e.g. after a long silence).
    public mutating func reset() {
        droppedBytes += buffer.count
        buffer.removeAll()
    }

    /// Feeds one USB transfer; returns every message it completes.
    public mutating func feed(_ transfer: [UInt8]) -> [Message] {
        var messages: [Message] = []
        var offset = 0
        while transfer.count - offset >= 4 {
            let n = Int(transfer[offset])
            let type = transfer[offset + 2]
            let isHeader = transfer[offset + 1] == 0 && transfer[offset + 3] == 0
                && (type == Framing.firstPacket || type == Framing.continuationPacket)
            guard isHeader, offset + 4 + n <= transfer.count else {
                // Anything after a valid packet that does not parse is padding; a transfer that does
                // not start with a packet header is noise.
                if offset == 0 { droppedBytes += transfer.count }
                break
            }
            let data = transfer[(offset + 4)..<(offset + 4 + n)]
            if type == Framing.firstPacket {
                if !buffer.isEmpty { droppedBytes += buffer.count }
                buffer = Array(data)
            } else if buffer.isEmpty {
                droppedBytes += n // continuation without a start
            } else {
                buffer += data
            }
            offset += 4 + n
            messages += drainCompleteMessages()
        }
        return messages
    }

    private mutating func drainCompleteMessages() -> [Message] {
        var out: [Message] = []
        while let length = Message.declaredLength(buffer), buffer.count >= length {
            guard length >= Message.headerSize, let message = try? Message(bytes: Array(buffer[0..<length])) else {
                droppedBytes += buffer.count
                buffer.removeAll()
                break
            }
            out.append(message)
            buffer.removeFirst(length)
        }
        return out
    }
}

// MARK: - Little-endian helpers

extension Array where Element == UInt8 {
    mutating func appendLE(_ value: UInt32) {
        append(UInt8(value & 0xFF))
        append(UInt8(value >> 8 & 0xFF))
        append(UInt8(value >> 16 & 0xFF))
        append(UInt8(value >> 24 & 0xFF))
    }

    mutating func setU32LE(_ value: UInt32, at offset: Int) {
        for k in 0..<4 { self[offset + k] = UInt8(value >> (8 * UInt32(k)) & 0xFF) }
    }
}

extension Collection where Element == UInt8, Index == Int {
    func u16LE(at offset: Int) -> UInt16 {
        let i = startIndex + offset
        return UInt16(self[i]) | UInt16(self[i + 1]) << 8
    }

    func u32LE(at offset: Int) -> UInt32 {
        let i = startIndex + offset
        return UInt32(self[i]) | UInt32(self[i + 1]) << 8 | UInt32(self[i + 2]) << 16 | UInt32(self[i + 3]) << 24
    }

    func f32LE(at offset: Int) -> Float { Float(bitPattern: u32LE(at: offset)) }

    public var hexString: String { map { String(format: "%02X", $0) }.joined(separator: " ") }
}
