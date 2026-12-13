import Foundation

/// Setlist names: 16 bytes of printable ASCII on the pedal.
public enum SetlistName {
    public static let length = 16

    /// The name in 16 bytes as they arrive from the pedal (up to the first zero, spaces trimmed).
    public static func text(of bytes: [UInt8]) -> String {
        let text = bytes.prefix { $0 != 0 }.prefix(length)
        return String(text.map { (0x20...0x7E).contains($0) ? Character(UnicodeScalar($0)) : "?" })
            .trimmingCharacters(in: .whitespaces)
    }

    /// A name as the pedal stores it: 16 bytes, padded with spaces.
    public static func bytes(_ name: String) -> [UInt8] {
        let text = Array(storable(name).utf8)
        return (0..<length).map { $0 < text.count ? text[$0] : 0x20 }
    }

    /// What the pedal can hold of `name`: printable ASCII (others become "?"), at most 16 characters.
    public static func storable(_ name: String) -> String {
        let ascii = name.unicodeScalars.map { (0x20...0x7E).contains($0.value) ? Character($0) : "?" }
        return String(String(ascii).trimmingCharacters(in: .whitespaces).prefix(length))
    }
}
