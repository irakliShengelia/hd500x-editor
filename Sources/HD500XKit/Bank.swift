import Foundation

/// Four presets, A–D, of one setlist: what the pedal's BANK switches step through.
public struct Bank: Equatable, Hashable, Sendable {
    public static let count = PresetLocation.presetsPerSet / 4

    public let set: Int
    /// 0–15 (bank 1–16).
    public let index: Int

    public init(set: Int, index: Int) {
        self.set = set
        self.index = index
    }

    public init(_ location: PresetLocation) {
        self.init(set: location.set, index: location.preset / 4)
    }

    public var number: Int { index + 1 }

    public func location(_ letter: Int) -> PresetLocation? {
        (0..<4).contains(letter) ? PresetLocation(set: set, preset: index * 4 + letter) : nil
    }

    public func stepped(_ offset: Int) -> Bank {
        Bank(set: set, index: ((index + offset) % Self.count + Self.count) % Self.count)
    }

    public static let letters = ["A", "B", "C", "D"]
}
