import Foundation

/// A single Main Route row after **reconciliation**: the faithful Part-1
/// transcription with the three Part-2a resolutions applied — oceanic designators
/// decoded, terminals resolved, and ground rows reclassified to `GND`.
///
/// Field names and JSON keys mirror the committed reconciled fixture
/// (`lx19_ewr_zrh.json`) so the reconciler's output can be diffed against it
/// key-for-key. Unlike ``OFPRawWaypointRow``, `flightLevel` is non-optional here:
/// a blank ground row has been reclassified to `GND`, so every row now carries a
/// definite vertical state. `fieldElevationFt` is new, non-null only on the
/// departure and arrival airport rows.
public struct OFPReconciledWaypointRow: Sendable, Codable {
    public var seq: Int
    public var ident: String
    public var airwayRaw: String?
    /// The POSITION-column second line, **or** the spelled-out oceanic designator
    /// filled in during reconciliation (`4730N05000W` for the table's `H4750`).
    public var fullnameRaw: String?
    public var firRaw: String?
    public var legDistanceNm: Int?
    public var inboundTrackDeg: Int?
    /// One of `GND`/`CLB`/`DSC`/`FLxxx`. Ground rows blank in the raw transcription
    /// are reclassified to `GND` here.
    public var flightLevel: String
    /// Field elevation in feet on the departure/arrival airport rows, else `nil`.
    public var fieldElevationFt: Int?
    public var ttmRaw: String?
    public var elapsedMinutes: Int?
    public var latitude: Double?
    public var longitude: Double?
    public var rawCoordinates: String?
    public var sourcePage: Int?

    /// How the coordinate was obtained — `.imported` for a value printed in the
    /// OFP (a table coordinate, or the header's departure box), `.derived` for one
    /// computed here (a decoded oceanic point, or the destination looked up in the
    /// airport table). Not part of the OFP transcription, so it is excluded from
    /// the JSON keys and the field-for-field comparison; the ``FlightPlan`` builder
    /// carries it onto each ``Waypoint``.
    public var coordinateProvenance: Provenance = .imported

    /// The resolved coordinate, or `nil` for an unresolved row.
    public var coordinate: Coordinate? {
        guard let latitude, let longitude else { return nil }
        return Coordinate(latitude: latitude, longitude: longitude)
    }

    public init(
        seq: Int,
        ident: String,
        airwayRaw: String? = nil,
        fullnameRaw: String? = nil,
        firRaw: String? = nil,
        legDistanceNm: Int? = nil,
        inboundTrackDeg: Int? = nil,
        flightLevel: String,
        fieldElevationFt: Int? = nil,
        ttmRaw: String? = nil,
        elapsedMinutes: Int? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        rawCoordinates: String? = nil,
        sourcePage: Int? = nil,
        coordinateProvenance: Provenance = .imported
    ) {
        self.seq = seq
        self.ident = ident
        self.airwayRaw = airwayRaw
        self.fullnameRaw = fullnameRaw
        self.firRaw = firRaw
        self.legDistanceNm = legDistanceNm
        self.inboundTrackDeg = inboundTrackDeg
        self.flightLevel = flightLevel
        self.fieldElevationFt = fieldElevationFt
        self.ttmRaw = ttmRaw
        self.elapsedMinutes = elapsedMinutes
        self.latitude = latitude
        self.longitude = longitude
        self.rawCoordinates = rawCoordinates
        self.sourcePage = sourcePage
        self.coordinateProvenance = coordinateProvenance
    }

    // `coordinateProvenance` (has a default) and the fixture's descriptive `note`
    // are intentionally absent — the JSON keys are exactly the transcription fields.
    private enum CodingKeys: String, CodingKey {
        case seq, ident
        case airwayRaw = "airway_raw"
        case fullnameRaw = "fullname_raw"
        case firRaw = "fir_raw"
        case legDistanceNm = "leg_distance_nm"
        case inboundTrackDeg = "inbound_track_deg"
        case flightLevel = "flight_level"
        case fieldElevationFt = "field_elevation_ft"
        case ttmRaw = "ttm_raw"
        case elapsedMinutes = "elapsed_minutes"
        case latitude, longitude
        case rawCoordinates = "raw_coordinates"
        case sourcePage = "source_page"
    }
}

/// The reconciled whole-document output: the same header and free-text regions as
/// the raw document, with the Main Route rows resolved.
public struct OFPReconciledDocument: Sendable {
    public var header: OFPRawHeader
    public var waypoints: [OFPReconciledWaypointRow]
    public var routeSummary: [String]
    public var atcFlightPlan: [String]

    public init(
        header: OFPRawHeader,
        waypoints: [OFPReconciledWaypointRow],
        routeSummary: [String] = [],
        atcFlightPlan: [String] = []
    ) {
        self.header = header
        self.waypoints = waypoints
        self.routeSummary = routeSummary
        self.atcFlightPlan = atcFlightPlan
    }
}
