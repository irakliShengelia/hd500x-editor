import Foundation
import Testing
@testable import HD500XKit

/// Builds preset bodies block by block.
struct BodyBuilder {
    var bytes = [UInt8](repeating: 0, count: PresetLayout.size)

    init(name: String = "Test") {
        for (i, c) in name.utf8.prefix(16).enumerated() { bytes[i] = c }
        for slot in BlockSlot.bodyOrder {
            let empty: UInt32
            if case .fx = slot { empty = PresetLayout.emptyFX } else { empty = PresetLayout.emptyAmpOrCab }
            bytes.setU32LE(empty, at: PresetBody.offset(of: slot))
        }
    }

    mutating func block(_ slot: BlockSlot, model: UInt32, lane: UInt8, position: UInt16 = 0, on: Bool = true,
                        params: [(UInt32, Float)] = []) {
        let base = PresetBody.offset(of: slot)
        bytes.setU32LE(model, at: base)
        bytes[base + 4] = UInt8(position & 0xFF)
        bytes[base + 5] = UInt8(position >> 8)
        bytes[base + 6] = lane
        bytes[base + 8] = on ? 1 : 0
        bytes[base + 11] = 1
        for (i, (id, value)) in params.enumerated() {
            let o = base + 16 + i * 20
            bytes.setU32LE(id, at: o)
            bytes.setU32LE(value.bitPattern, at: o + 4)
        }
    }

    var body: PresetBody { try! PresetBody(bytes: bytes) }
}

@Suite("Live mirror")
struct LiveMirrorTests {
    func sample() -> PresetBody {
        var b = BodyBuilder()
        b.block(.ampA, model: 0x0007_0008, lane: 7, params: [(0x3F10_0000, 0.5), (0x3F10_0003, 0.3)])
        b.block(.fx(7), model: 0x0205_000D, lane: 0, on: false)
        return b.body
    }

    @Test func knobTurnUpdatesTheParameter() {
        var body = sample()
        let e = PODEvent.parameterChanged(field: .value, slot: .ampA, item: 0, parameterID: 0x3F10_0003, value: 0.8)
        #expect(body.apply(e) == .applied)
        #expect(body.blocks[0].parameters.first { $0.id == 0x3F10_0003 }?.value == 0.8)
        #expect(body.blocks[0].parameters.first { $0.id == 0x3F10_0000 }?.value == 0.5) // untouched
    }

    @Test func footswitchUpdatesActiveFlag() {
        var body = sample()
        #expect(!body.blocks[10].isActive)
        #expect(body.apply(.bypassChanged(slot: .fx(7), item: 10, on: true)) == .applied)
        #expect(body.blocks[10].isActive)
    }

    @Test func unknownParameterOrNewModelNeedsAReload() {
        var body = sample()
        let unknown = PODEvent.parameterChanged(field: .value, slot: .ampA, item: 0, parameterID: 0x3F10_0009, value: 1)
        #expect(body.apply(unknown) == .needsReload)
        #expect(body.apply(.modelChanged(slot: .cabA, item: 1, modelType: 0x0107_000A)) == .needsReload)
        #expect(body.apply(.expressionPedal(pedal: 2, position: 0.4)) == .notApplicable)
        #expect(body == sample()) // nothing written for those
    }
}

@Suite("Signal chain")
struct SignalChainTests {
    @Test func singleAmpPreset() {
        var b = BodyBuilder()
        b.block(.fx(7), model: 0x0205_000D, lane: 0, position: 0)
        b.block(.fx(3), model: 0x0202_0013, lane: 0, position: 1)
        b.block(.ampA, model: 0x0007_0008, lane: 7, position: 5)
        b.block(.cabA, model: 0x0107_000C, lane: 7, position: 6)
        b.block(.cabB, model: 0x0107_0005, lane: 8, position: 3, on: false) // leftover cab, no amp B
        b.block(.fx(2), model: 0x0203_0020, lane: 5, position: 0)
        let chain = SignalChain(b.body)
        #expect(chain.pre.map(\.slot) == [.fx(7), .fx(3)])
        #expect(chain.pathA.map(\.slot) == [.ampA, .cabA])
        #expect(chain.pathB.isEmpty)
        #expect(!chain.isDualPath)
        #expect(chain.post.map(\.slot) == [.fx(2)])
        #expect(chain.unplaced.isEmpty)
    }

    @Test func dualAmpPresetOrdersEachPath() {
        var b = BodyBuilder()
        b.block(.ampA, model: 0x0007_0001, lane: 7)
        b.block(.cabA, model: 0x0107_0001, lane: 7)
        b.block(.ampB, model: 0x0007_0002, lane: 8)
        b.block(.cabB, model: 0x0107_0002, lane: 8)
        b.block(.fx(1), model: 0x0200_0001, lane: 1, position: 2)
        b.block(.fx(2), model: 0x0200_0002, lane: 1, position: 1)
        b.block(.fx(3), model: 0x0200_0003, lane: 4)
        b.block(.fx(4), model: 0x0200_0004, lane: 9) // unknown lane
        let chain = SignalChain(b.body)
        #expect(chain.pathA.map(\.slot) == [.fx(2), .fx(1), .ampA, .cabA])
        #expect(chain.pathB.map(\.slot) == [.ampB, .cabB, .fx(3)])
        #expect(chain.isDualPath)
        #expect(chain.unplaced.map(\.slot) == [.fx(4)])
    }
}
