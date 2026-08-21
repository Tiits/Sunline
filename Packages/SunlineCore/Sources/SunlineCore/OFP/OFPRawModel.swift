import Foundation

/// A single Main Route waypoint row, transcribed **faithfully** from the OFP —
/// exactly what is printed, with no reconciliation. Field names and JSON keys
/// mirror the hand transcription so the parser's output can be diffed against it
/// key-for-key.
///
/// Nullable fields are null when the OFP prints nothing there (a named fix with
/// no coordinate, a stub row with no TTM), never invented. Oceanic designators
/// are **not** decoded, terminals are **not** resolved, and ground rows are
/// **not** reclassified — all of that is Part 2.
public struct OFPRawWaypointRow: Sendable, Codable, Equatable {
    /// 1-based position of the row in the Main Route table.
    public var seq: Int
    /// The POSITION-column identifier (`MERIT`, `TOC`, `H4750`, `FUEL CHECK`).
    public var ident: String
    /// The literal AWY-column entry (`DCT`, `TOC`, `ETOPS`, `TAXI`, `N217B`, …);
    /// not always a real airway.
    public var airwayRaw: String?
    /// The POSITION-column second line (a full name like `HARTFORD`, or the
    /// printed coordinate string when the row carries one).
    public var fullnameRaw: String?
    /// The POSITION-column third line (an FIR/boundary designator).
    public var firRaw: String?
    /// Great-circle leg distance from the previous row, in nm (DIST sub-field).
    public var legDistanceNm: Int?
    /// The parenthesised value of the MT (TT) column — **true** track from the
    /// previous row, in degrees. Part 2 needs this for dead reckoning.
    public var inboundTrackDeg: Int?
    /// The FL sub-field verbatim as a state: `CLB`, `DSC`, or `FLxxx`. Null when
    /// the column is blank (the ground/taxi rows) — Part 1 does not invent `GND`.
    public var flightLevel: String?
    /// The TTM column string exactly as printed, in `H.MM` (e.g. `6.45`).
    public var ttmRaw: String?
    /// `ttmRaw` converted from `H.MM` to whole minutes since brake release.
    public var elapsedMinutes: Int?
    /// Decimal-degree latitude parsed from `rawCoordinates` (N/E positive).
    public var latitude: Double?
    /// Decimal-degree longitude parsed from `rawCoordinates` (N/E positive).
    public var longitude: Double?
    /// The printed `DDMM.M`/`DDDMM.M` coordinate string, when the row has one.
    public var rawCoordinates: String?
    /// The 1-based PDF page the row was read from.
    public var sourcePage: Int?

    public init(
        seq: Int,
        ident: String,
        airwayRaw: String? = nil,
        fullnameRaw: String? = nil,
        firRaw: String? = nil,
        legDistanceNm: Int? = nil,
        inboundTrackDeg: Int? = nil,
        flightLevel: String? = nil,
        ttmRaw: String? = nil,
        elapsedMinutes: Int? = nil,
        latitude: Double? = nil,
        longitude: Double? = nil,
        rawCoordinates: String? = nil,
        sourcePage: Int? = nil
    ) {
        self.seq = seq
        self.ident = ident
        self.airwayRaw = airwayRaw
        self.fullnameRaw = fullnameRaw
        self.firRaw = firRaw
        self.legDistanceNm = legDistanceNm
        self.inboundTrackDeg = inboundTrackDeg
        self.flightLevel = flightLevel
        self.ttmRaw = ttmRaw
        self.elapsedMinutes = elapsedMinutes
        self.latitude = latitude
        self.longitude = longitude
        self.rawCoordinates = rawCoordinates
        self.sourcePage = sourcePage
    }

    private enum CodingKeys: String, CodingKey {
        case seq, ident
        case airwayRaw = "airway_raw"
        case fullnameRaw = "fullname_raw"
        case firRaw = "fir_raw"
        case legDistanceNm = "leg_distance_nm"
        case inboundTrackDeg = "inbound_track_deg"
        case flightLevel = "flight_level"
        case ttmRaw = "ttm_raw"
        case elapsedMinutes = "elapsed_minutes"
        case latitude, longitude
        case rawCoordinates = "raw_coordinates"
        case sourcePage = "source_page"
    }
}

/// The header identity + time bases the parser can recover from the whitelisted
/// regions of the OFP. Fields are optional because the committed fixture is
/// redacted (registration dropped) and some header figures live in page-1
/// regions that are not whitelisted.
public struct OFPRawHeader: Sendable, Codable, Equatable {
    public var callsignAtc: String?
    public var flightNumber: String?
    public var aircraftType: String?
    public var departureIcao: String?
    public var arrivalIcao: String?
    /// Flight-plan date as printed in the page header (`18Aug26`).
    public var dateRaw: String?
    /// OFP release string from the page header (`RLS 6 / 18Aug26 01.33Z`).
    public var ofpRelease: String?

    // Departure position and field elevation, printed on page 1 of this OFP
    // (the airport box, e.g. `N4041.5 W07410.1` / `18ft`). These are header
    // fields, not Main Route row data: the runway row genuinely carries no
    // coordinate, so it stays null and Part 2 reads the terminal from here
    // rather than reaching back into the PDF.
    public var departureRawCoordinates: String?
    public var departureLatitude: Double?
    public var departureLongitude: Double?
    public var departureFieldElevationFt: Int?

    // The three genuinely disagreeing time bases, captured all three — none
    // chosen over the others. See ``OFPTimeBase``.
    public var scheduledBlock: OFPTimeBase?
    public var estimatedBlock: OFPTimeBase?
    public var atcPlan: OFPTimeBase?

    // Component times used by the block-time self-consistency identity.
    public var taxiOutRaw: String?
    public var taxiInRaw: String?

    public init(
        callsignAtc: String? = nil,
        flightNumber: String? = nil,
        aircraftType: String? = nil,
        departureIcao: String? = nil,
        arrivalIcao: String? = nil,
        dateRaw: String? = nil,
        ofpRelease: String? = nil,
        departureRawCoordinates: String? = nil,
        departureLatitude: Double? = nil,
        departureLongitude: Double? = nil,
        departureFieldElevationFt: Int? = nil,
        scheduledBlock: OFPTimeBase? = nil,
        estimatedBlock: OFPTimeBase? = nil,
        atcPlan: OFPTimeBase? = nil,
        taxiOutRaw: String? = nil,
        taxiInRaw: String? = nil
    ) {
        self.callsignAtc = callsignAtc
        self.flightNumber = flightNumber
        self.aircraftType = aircraftType
        self.departureIcao = departureIcao
        self.arrivalIcao = arrivalIcao
        self.dateRaw = dateRaw
        self.ofpRelease = ofpRelease
        self.departureRawCoordinates = departureRawCoordinates
        self.departureLatitude = departureLatitude
        self.departureLongitude = departureLongitude
        self.departureFieldElevationFt = departureFieldElevationFt
        self.scheduledBlock = scheduledBlock
        self.estimatedBlock = estimatedBlock
        self.atcPlan = atcPlan
        self.taxiOutRaw = taxiOutRaw
        self.taxiInRaw = taxiInRaw
    }
}

/// One of the header's block-time bases: an off/on pair and the block figure the
/// OFP prints for it. These three disagree; the OFP carries all of them.
public struct OFPTimeBase: Sendable, Codable, Equatable {
    /// Off-block/EOBT string as printed (`01.45z`, `02.50z`, `0225`).
    public var off: String
    /// On-block/arrival string as printed (`09.30z`, `09.58z`). The ATC base
    /// prints no on-block — it carries EOBT and a total EET — so this is nil there.
    public var on: String?
    /// Block/EET figure as printed (`07.45`, `07.08`, `0717`), when the OFP
    /// prints one for this base.
    public var block: String?

    public init(off: String, on: String? = nil, block: String? = nil) {
        self.off = off
        self.on = on
        self.block = block
    }
}

/// The parser's whole-document output: header, the ordered Main Route rows, and
/// the verbatim free-text regions Part 2 will consume.
public struct OFPRawDocument: Sendable, Codable, Equatable {
    public var header: OFPRawHeader
    public var waypoints: [OFPRawWaypointRow]
    /// The Route Summary block, verbatim (one string per printed line).
    public var routeSummary: [String]
    /// The ATC Flight Plan block, ICAO Items 7–16 only, verbatim.
    public var atcFlightPlan: [String]

    public init(
        header: OFPRawHeader,
        waypoints: [OFPRawWaypointRow],
        routeSummary: [String] = [],
        atcFlightPlan: [String] = []
    ) {
        self.header = header
        self.waypoints = waypoints
        self.routeSummary = routeSummary
        self.atcFlightPlan = atcFlightPlan
    }
}
