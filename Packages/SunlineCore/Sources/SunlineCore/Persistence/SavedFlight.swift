import Foundation

/// Where a saved flight's anchor (takeoff) came from.
///
/// The three OFP bases plus the two non-OFP origins: an arbitrary time the user dialled
/// in, and the bundled sample's fixed anchor.
public enum TakeoffSource: String, Sendable, Hashable, Codable {
    case scheduled
    case estimated
    case atc
    case manual
    case sample

    /// The record-level source for a chosen OFP time base.
    public init(base: OFPTimeBaseKind) {
        switch base {
        case .scheduled: self = .scheduled
        case .estimated: self = .estimated
        case .atc: self = .atc
        }
    }
}

/// Raised when a saved-flight record cannot be decoded.
public enum SavedFlightError: Error, Equatable, CustomStringConvertible {
    /// The record's `schemaVersion` is not the one this build understands. Decoding
    /// **fails loudly** rather than guessing — a record from a newer app, or a format
    /// that changed underneath us, must never be silently half-read.
    case unsupportedSchemaVersion(found: Int, supported: Int)

    public var description: String {
        switch self {
        case .unsupportedSchemaVersion(let found, let supported):
            return
                "saved-flight schema version \(found) is not supported (this build reads version \(supported))"
        }
    }
}

/// A persisted flight — the on-disk unit of the app's library and the record format
/// of the empirical-depression **calibration dataset**. It must outlive several
/// versions of this app, so it is a plain, versioned, self-describing document.
///
/// It holds the finished ``FlightPlan`` (with its per-field provenance and dead-reckoning
/// confidence), which OFP time base the anchor came from and **every** candidate base
/// as evidence, the OFP identity it was imported from, the ``SolarEventReport`` computed
/// at save time, and a — currently empty — array of crew ``FlightObservation``s.
///
/// ## Schema versioning
///
/// ``schemaVersion`` is decoded **first**; a value this build does not recognise throws
/// ``SavedFlightError/unsupportedSchemaVersion(found:supported:)`` before any field is
/// read. Combined with the committed v1 compatibility fixture (decoded, never
/// re-encoded, by the test suite), this is what makes a breaking change to the format
/// *fail* rather than pass silently.
public struct SavedFlight: Sendable, Codable, Identifiable {

    /// The schema this build writes and is the only one it reads.
    public static let currentSchemaVersion = 1

    /// The on-disk schema version. Always ``currentSchemaVersion`` for a value this
    /// build constructs; validated on decode.
    public private(set) var schemaVersion: Int

    /// Stable record identity (also the file's logical id).
    public var id: UUID
    /// When the record was written.
    public var savedAt: Date

    /// The finished plan — dead-reckoned, with provenance and derived confidence intact.
    /// Its `anchor` is the single source of truth for the takeoff instant.
    public var plan: FlightPlan
    /// Which base ``plan``'s anchor was taken from.
    public var takeoffSource: TakeoffSource
    /// Every takeoff the OFP header could offer, kept as evidence (see ``SuggestedTakeoff``).
    /// Empty for a non-OFP flight (the sample, or a hand-anchored plan).
    public var candidateTakeoffs: [SuggestedTakeoff]
    /// The OFP this was imported from, or `nil` for the sample / a non-imported plan.
    public var source: FlightPlanSource?
    /// The report as computed at save time — the audit copy. The live screen recomputes
    /// from ``plan`` (deterministically identical); this is what the format pins.
    public var report: SolarEventReport
    /// Crew observations of the real events. Empty until entry exists; the field is here
    /// now so adding it needs no migration.
    public var observations: [FlightObservation]

    public init(
        id: UUID = UUID(),
        savedAt: Date,
        plan: FlightPlan,
        takeoffSource: TakeoffSource,
        candidateTakeoffs: [SuggestedTakeoff] = [],
        source: FlightPlanSource? = nil,
        report: SolarEventReport,
        observations: [FlightObservation] = []
    ) {
        self.schemaVersion = Self.currentSchemaVersion
        self.id = id
        self.savedAt = savedAt
        self.plan = plan
        self.takeoffSource = takeoffSource
        self.candidateTakeoffs = candidateTakeoffs
        self.source = source
        self.report = report
        self.observations = observations
    }

    // MARK: - Codable (schema-version-first)

    private enum CodingKeys: String, CodingKey {
        case schemaVersion, id, savedAt, plan, takeoffSource, candidateTakeoffs, source, report,
            observations
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let version = try container.decode(Int.self, forKey: .schemaVersion)
        guard version == Self.currentSchemaVersion else {
            throw SavedFlightError.unsupportedSchemaVersion(
                found: version, supported: Self.currentSchemaVersion)
        }
        self.schemaVersion = version
        self.id = try container.decode(UUID.self, forKey: .id)
        self.savedAt = try container.decode(Date.self, forKey: .savedAt)
        self.plan = try container.decode(FlightPlan.self, forKey: .plan)
        self.takeoffSource = try container.decode(TakeoffSource.self, forKey: .takeoffSource)
        self.candidateTakeoffs = try container.decode(
            [SuggestedTakeoff].self, forKey: .candidateTakeoffs)
        self.source = try container.decodeIfPresent(FlightPlanSource.self, forKey: .source)
        self.report = try container.decode(SolarEventReport.self, forKey: .report)
        self.observations = try container.decode([FlightObservation].self, forKey: .observations)
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(schemaVersion, forKey: .schemaVersion)
        try container.encode(id, forKey: .id)
        try container.encode(savedAt, forKey: .savedAt)
        try container.encode(plan, forKey: .plan)
        try container.encode(takeoffSource, forKey: .takeoffSource)
        try container.encode(candidateTakeoffs, forKey: .candidateTakeoffs)
        try container.encodeIfPresent(source, forKey: .source)
        try container.encode(report, forKey: .report)
        try container.encode(observations, forKey: .observations)
    }

    // MARK: - The record's JSON dialect

    /// ISO-8601 in UTC — value-type styles (unlike the class-based `ISO8601DateFormatter`,
    /// so they are `Sendable` and safe to share). The fractional style parses incoming
    /// strings; the whole-second style formats the exact-second base of the stable encoder.
    private static let iso8601 = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    private static let iso8601WholeSecond = Date.ISO8601FormatStyle(
        includingFractionalSeconds: false)

    /// Format `date` as an ISO-8601 string at whole-millisecond precision, **rounded to
    /// nearest** and *idempotent under a decode round-trip*: `encode(decode(encode(x)))`
    /// reproduces `encode(x)` for every instant.
    ///
    /// This is load-bearing. The library's determinism contract is that recomputing a
    /// saved flight's report reproduces the stored bytes exactly, which is what keeps a
    /// crew observation bound to its event and lets the detail screen assert "byte for
    /// byte" honestly. `ISO8601FormatStyle`'s own fractional formatter breaks that: it
    /// *truncates* the sub-millisecond remainder of the instant's `Double`, so a raw
    /// computed time and the same time after a parse round-trip format to millisecond
    /// values that differ by one for roughly half of all instants — a coin-flip false
    /// "differs" that a waypoint edit surfaced by landing a sunrise on 06:18:46.405Z.
    ///
    /// The fix works on the integer-millisecond grid with round-to-nearest, and formats
    /// the whole-second part on an exactly-representable Date so no sub-second `Double`
    /// artefact leaks in. Decoding snaps back to the same grid, so one decode reaches a
    /// fixed point (measured 0 drift over 300 000 instants).
    static func millisecondStableString(_ date: Date) -> String {
        let epochMilliseconds = (date.timeIntervalSince1970 * 1000).rounded()
        var seconds = (epochMilliseconds / 1000).rounded(.down)
        var milliseconds = Int(epochMilliseconds - seconds * 1000)
        if milliseconds >= 1000 {  // guard the rare seconds-boundary carry
            milliseconds -= 1000
            seconds += 1
        }
        let base = iso8601WholeSecond.format(Date(timeIntervalSince1970: seconds))  // …:46Z
        return String(base.dropLast()) + String(format: ".%03dZ", milliseconds)
    }

    /// Parse an ISO-8601 date and snap it to the nearest whole millisecond — the inverse
    /// of ``millisecondStableString(_:)``. Tolerant of any fractional-second precision, so
    /// the committed v1 fixture and any externally written record still decode.
    static func parseMillisecondStable(_ raw: String) throws -> Date {
        let parsed = try iso8601.parse(raw)
        let epochMilliseconds = (parsed.timeIntervalSince1970 * 1000).rounded()
        return Date(timeIntervalSince1970: epochMilliseconds / 1000)
    }

    /// The encoder for library files: human-readable and diffable — pretty-printed,
    /// keys sorted, slashes unescaped, stable millisecond ISO-8601 dates throughout.
    public static func makeEncoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .custom { date, encoder in
            var container = encoder.singleValueContainer()
            try container.encode(millisecondStableString(date))
        }
        return encoder
    }

    /// The matching decoder. An unparseable date fails loudly, like an unknown version.
    public static func makeDecoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .custom { decoder in
            let container = try decoder.singleValueContainer()
            let raw = try container.decode(String.self)
            do {
                return try parseMillisecondStable(raw)
            } catch {
                throw DecodingError.dataCorrupted(
                    .init(
                        codingPath: decoder.codingPath,
                        debugDescription: "not an ISO-8601 date: \(raw)"))
            }
        }
        return decoder
    }
}
