import Foundation

/// Decoding of the oceanic waypoint designators an OFP prints on ocean crossings.
///
/// The Main Route table abbreviates them (`H4750`, `4940N`, `5130N`, `H5220`)
/// while the Route Summary / ATC flight-plan block spells them in full
/// (`4730N05000W`, `49N040W`, `51N030W`, `5230N02000W`). Reconciliation matches
/// the two sequences and decodes the **full** form, whose grammar is the ICAO
/// Doc 4444 convention and is decoded here in full generality; the abbreviated
/// form is the operator's own shorthand and is used only to *cross-check* the
/// match, never as the coordinate source.
///
/// The full grammar (both hemispheres, whole and half degrees):
/// - **whole degrees** — `DD[NS]DDD[EW]`, e.g. `49N040W` = 49°N 040°W;
/// - **degrees + minutes** — `DDMM[NS]DDDMM[EW]`, e.g. `4730N05000W` =
///   47°30′N 050°00′W (the half-degree points ride this form).
///
/// The two forms are distinguished by length, not by guessing: a 2-digit latitude
/// field is whole degrees, a 4-digit latitude field is degrees-and-minutes.
public enum OceanicDesignator {

    // MARK: - Full designator → coordinate

    /// Decode a spelled-out ICAO oceanic designator into signed decimal degrees
    /// (N/E positive), rounded to the OFP's 0.1-arcminute precision (4 dp), or
    /// `nil` if `text` is not a designator.
    public static func decode(_ text: String) -> Coordinate? {
        // Whole degrees: DD [NS] DDD [EW].
        if let m = firstMatch(text, #"^(\d{2})([NS])(\d{3})([EW])$"#),
            let latDeg = Double(m[1]), let lonDeg = Double(m[3])
        {
            return coordinate(
                latitudeDegrees: latDeg, latitudeMinutes: 0, latitudeSign: m[2],
                longitudeDegrees: lonDeg, longitudeMinutes: 0, longitudeSign: m[4])
        }
        // Degrees + minutes: DD MM [NS] DDD MM [EW].
        if let m = firstMatch(text, #"^(\d{2})(\d{2})([NS])(\d{3})(\d{2})([EW])$"#),
            let latDeg = Double(m[1]), let latMin = Double(m[2]),
            let lonDeg = Double(m[4]), let lonMin = Double(m[5]),
            latMin < 60, lonMin < 60
        {
            return coordinate(
                latitudeDegrees: latDeg, latitudeMinutes: latMin, latitudeSign: m[3],
                longitudeDegrees: lonDeg, longitudeMinutes: lonMin, longitudeSign: m[6])
        }
        return nil
    }

    private static func coordinate(
        latitudeDegrees: Double, latitudeMinutes: Double, latitudeSign: String,
        longitudeDegrees: Double, longitudeMinutes: Double, longitudeSign: String
    ) -> Coordinate {
        let lat = (latitudeDegrees + latitudeMinutes / 60) * (latitudeSign == "S" ? -1 : 1)
        let lon = (longitudeDegrees + longitudeMinutes / 60) * (longitudeSign == "W" ? -1 : 1)
        return Coordinate(latitude: round4(lat), longitude: round4(lon))
    }

    // MARK: - Coordinate → OFP DDMM.M string

    /// Re-encode a coordinate into the OFP's printed `DDMM.M`/`DDDMM.M` form
    /// (`N4730.0W05000.0`), so a decoded designator carries a `rawCoordinates`
    /// string in the same shape as a printed one.
    public static func encodeOFPString(_ coordinate: Coordinate) -> String {
        let (latDeg, latMin) = degreesMinutes(abs(coordinate.latitude))
        let (lonDeg, lonMin) = degreesMinutes(abs(coordinate.longitude))
        return String(
            format: "%@%02d%04.1f%@%03d%04.1f",
            coordinate.latitude >= 0 ? "N" : "S", latDeg, latMin,
            coordinate.longitude >= 0 ? "E" : "W", lonDeg, lonMin)
    }

    /// Split a non-negative degree value into whole degrees and decimal minutes,
    /// rounded to 0.1′, carrying 60.0′ up into the next degree.
    private static func degreesMinutes(_ value: Double) -> (degrees: Int, minutes: Double) {
        var degrees = Int(value.rounded(.down))
        var minutes = ((value - Double(degrees)) * 60 * 10).rounded() / 10
        if minutes >= 60 {
            minutes -= 60
            degrees += 1
        }
        return (degrees, minutes)
    }

    // MARK: - Abbreviated form (cross-check only)

    /// The digits an operator's abbreviated designator encodes: the whole degrees
    /// of latitude and longitude, the latitude hemisphere, and whether it is a
    /// half-degree (`H`-prefixed) point.
    ///
    /// Two shorthand shapes occur on North-Atlantic tracks, both taking longitude
    /// as west by context (the abbreviation carries no longitude hemisphere):
    /// - `HAABB` — a half-degree point at `AA°30′` latitude, `BB°` longitude;
    /// - `AABB[NS]` — a whole-degree point at `AA°` latitude, `BB°` longitude.
    public struct Abbreviation: Sendable, Equatable {
        public var latitudeDegrees: Int
        public var longitudeDegrees: Int
        public var latitudeIsNorth: Bool
        public var isHalfDegree: Bool
    }

    /// Parse an abbreviated designator's digits, or `nil` if it is not one of the
    /// recognised shorthand shapes.
    public static func parseAbbreviation(_ text: String) -> Abbreviation? {
        if let m = firstMatch(text, #"^H(\d{2})(\d{2})$"#),
            let lat = Int(m[1]), let lon = Int(m[2])
        {
            return Abbreviation(
                latitudeDegrees: lat, longitudeDegrees: lon,
                latitudeIsNorth: true, isHalfDegree: true)
        }
        if let m = firstMatch(text, #"^(\d{2})(\d{2})([NS])$"#),
            let lat = Int(m[1]), let lon = Int(m[2])
        {
            return Abbreviation(
                latitudeDegrees: lat, longitudeDegrees: lon,
                latitudeIsNorth: m[3] == "N", isHalfDegree: false)
        }
        return nil
    }

    /// Whether an abbreviated designator's own digits agree with the coordinate a
    /// full designator decoded to — an independent guard against a positional
    /// mismatch pairing the wrong points. Checks the whole degrees of latitude and
    /// longitude, the latitude hemisphere, and the half-degree flag (a `H` point's
    /// latitude sits at `…°30′`, a whole point's at `…°00′`). Longitude hemisphere
    /// is not encoded in the shorthand and is left to the leg-distance guard.
    ///
    /// Returns `nil` when `abbreviation` is not a recognised shorthand shape — the
    /// caller then leans on the count and leg-distance guards alone.
    public static func abbreviationAgrees(_ abbreviation: String, with coordinate: Coordinate)
        -> Bool?
    {
        guard let abbr = parseAbbreviation(abbreviation) else { return nil }
        let (latDeg, latMin) = degreesMinutes(abs(coordinate.latitude))
        let (lonDeg, _) = degreesMinutes(abs(coordinate.longitude))
        let expectedLatMinutes = abbr.isHalfDegree ? 30.0 : 0.0
        return latDeg == abbr.latitudeDegrees
            && lonDeg == abbr.longitudeDegrees
            && (coordinate.latitude >= 0) == abbr.latitudeIsNorth
            && abs(latMin - expectedLatMinutes) < 0.05
    }

    // MARK: - Helpers

    private static func round4(_ value: Double) -> Double {
        (value * 10_000).rounded() / 10_000
    }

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
