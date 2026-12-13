import Foundation

/// A sound's tempo: preset setting 0x17 (BPM, a float), kept at preset offset 0xD58. Delays and
/// modulations with TEMPO SYNC follow it.
public enum Tempo {
    public static let settingID: UInt32 = 0x17
    /// The pedal's tempo range.
    public static let range: ClosedRange<Float> = 30...240

    public static func clamped(_ bpm: Float) -> Float { min(max(bpm, range.lowerBound), range.upperBound) }

    /// "120", "96.5": whole numbers without a decimal.
    public static func text(_ bpm: Float) -> String {
        let tenths = (bpm * 10).rounded() / 10
        return tenths == tenths.rounded() ? String(format: "%.0f", tenths) : String(format: "%.1f", tenths)
    }
}

/// Works out a tempo from taps, like a TAP switch. A pause of more than 2.5 s starts again (as
/// Line 6's editor does); the tempo is the average of the last few gaps, to the nearest 0.1 BPM.
public struct TapTempo: Equatable, Sendable {
    public static let maxGap: TimeInterval = 2.5
    public static let gapsAveraged = 4

    public private(set) var taps: [TimeInterval] = []

    public init() {}

    /// Records a tap at `time` (seconds); returns the tempo once there are two taps in a row.
    public mutating func tap(at time: TimeInterval) -> Float? {
        if let last = taps.last, time - last > Self.maxGap || time <= last { taps = [] }
        taps.append(time)
        taps = Array(taps.suffix(Self.gapsAveraged + 1))
        guard taps.count >= 2 else { return nil }
        let average = (taps.last! - taps.first!) / Double(taps.count - 1)
        let bpm = Float(60 / average)
        return Tempo.clamped((bpm * 10).rounded() / 10)
    }

    public mutating func reset() { taps = [] }
}
