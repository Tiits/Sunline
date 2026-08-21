import Foundation

/// The trap-prone scalar conversions of the OFP row, isolated so each can be
/// tested on its own. Every one of these has bitten a naive reader:
/// `H.MM` mistaken for decimal hours, `DDMM.M` mistaken for decimal degrees, the
/// true track hidden in parentheses, the FL column's `CLB`/`DSC` states mistaken
/// for a missing number.
public enum OFPFieldScalars {

    /// Convert a string printed as `H.MM` (hours.minutes) to whole minutes.
    ///
    /// **This is not decimal hours.** `6.45` is 6 h 45 m = 405 min, not 6.75 h.
    /// The minutes field is always two digits and must be < 60. An empty hours
    /// field is accepted so the taxi figures printed as `.19` / `.04` parse as
    /// 19 and 4 minutes.
    ///
    /// - Returns: minutes, or `nil` if `raw` is not `^\d*\.\d\d$` with a valid
    ///   minutes field.
    public static func ttmMinutes(_ raw: String) -> Int? {
        let parts = raw.split(separator: ".", omittingEmptySubsequences: false)
        guard parts.count == 2, parts[1].count == 2,
            let minutes = Int(parts[1]), minutes >= 0, minutes < 60
        else { return nil }
        let hours = parts[0].isEmpty ? 0 : Int(parts[0])
        guard let hours, hours >= 0 else { return nil }
        return hours * 60 + minutes
    }

    /// A coordinate parsed from the OFP's `DDMM.M`/`DDDMM.M` format.
    public struct Coordinate: Sendable, Equatable {
        public var latitude: Double
        public var longitude: Double
    }

    /// Parse a printed coordinate like `N4221.4W07019.4` (degrees + decimal
    /// minutes) into signed decimal degrees (N/E positive), rounded to the OFP's
    /// 0.1-arcminute precision (4 decimal places).
    ///
    /// **Not** decimal degrees: `N4221.4` is 42° 21.4′ N, i.e.
    /// 42 + 21.4/60 = 42.3567°, not 42.214°.
    ///
    /// - Returns: the coordinate, or `nil` if `raw` does not match the format
    ///   (a plain fix name like `HARTFORD` returns `nil`).
    public static func coordinate(_ raw: String) -> Coordinate? {
        // [NS] DD MM.M [EW] DDD MM.M
        let pattern = #"^([NS])(\d{2})(\d{2}\.\d)([EW])(\d{3})(\d{2}\.\d)$"#
        guard let match = firstMatch(raw, pattern), match.count == 7 else { return nil }
        guard
            let latDeg = Double(match[2]), let latMin = Double(match[3]),
            let lonDeg = Double(match[5]), let lonMin = Double(match[6])
        else { return nil }
        let lat = (latDeg + latMin / 60) * (match[1] == "S" ? -1 : 1)
        let lon = (lonDeg + lonMin / 60) * (match[4] == "W" ? -1 : 1)
        return Coordinate(latitude: round4(lat), longitude: round4(lon))
    }

    /// Split the MT (TT) column value `MMM(TTT)` into magnetic and true tracks.
    /// `062(049)` → (magnetic 62, true 49). The parenthesised value is the one
    /// Part 2 needs.
    ///
    /// - Returns: `(magnetic, true)`, or `nil` if `raw` is not `MMM(TTT)`.
    public static func magneticAndTrueTrack(_ raw: String) -> (magnetic: Int, true: Int)? {
        let pattern = #"^(\d{1,3})\((\d{1,3})\)$"#
        guard let match = firstMatch(raw, pattern), match.count == 3,
            let magnetic = Int(match[1]), let trueTrack = Int(match[2])
        else { return nil }
        return (magnetic, trueTrack)
    }

    /// Normalise the FL sub-field to the transcription's vocabulary.
    /// `CLB`/`DSC` pass through; a bare three-digit level `370` becomes `FL370`.
    /// Anything else (blank) yields `nil` — Part 1 never invents `GND`.
    public static func flightLevel(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed == "CLB" || trimmed == "DSC" { return trimmed }
        if trimmed.count == 3, trimmed.allSatisfy(\.isNumber) { return "FL" + trimmed }
        return nil
    }

    // MARK: - Helpers

    private static func round4(_ value: Double) -> Double {
        (value * 10_000).rounded() / 10_000
    }

    /// Return the capture groups (group 0 = whole match) of the first match of
    /// `pattern` in `text`, or `nil`.
    private static func firstMatch(_ text: String, _ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        var groups: [String] = []
        for i in 0..<match.numberOfRanges {
            guard let r = Range(match.range(at: i), in: text) else { return nil }
            groups.append(String(text[r]))
        }
        return groups
    }
}
