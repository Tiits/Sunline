import Foundation

/// Provenance of a saved flight: which OFP it was imported from.
///
/// A saved flight is a datum in the empirical-depression calibration set, and an
/// observation is only meaningful against the document it was made under — OFPs are
/// re-released before departure, so "RLS 6" and "RLS 7" are different flights for
/// this purpose. This records enough to identify that document.
///
/// It is a **curated whitelist**, not a dump of ``OFPRawHeader``: the record copies
/// exactly the identity fields below and nothing else, so a field added to the header
/// later — an aircraft registration, say — cannot start being persisted by accident.
/// Aircraft registration is deliberately never stored (the same reasoning that
/// redacts it from the test fixture); the parser does not even extract it. The ATC
/// callsign and the departure airport's position are also left out — not sensitive,
/// but outside the identity this record needs.
public struct FlightPlanSource: Sendable, Hashable, Codable {
    /// Commercial flight number (`LX19`).
    public var flightNumber: String?
    /// Departure airport ICAO (`KEWR`).
    public var originICAO: String?
    /// Destination airport ICAO (`LSZH`).
    public var destinationICAO: String?
    /// Aircraft ICAO type designator (`B77W`) — the type, never the registration.
    public var aircraftType: String?
    /// Flight-plan date as printed in the OFP page header (`18Aug26`).
    public var ofpDate: String?
    /// OFP release marker (`RLS 6 / 18Aug26 01.33Z`) — which re-release this was.
    public var ofpRelease: String?
    /// File name of the imported source PDF (name only, not a full path).
    public var sourceFilename: String

    public init(
        flightNumber: String?,
        originICAO: String?,
        destinationICAO: String?,
        aircraftType: String?,
        ofpDate: String?,
        ofpRelease: String?,
        sourceFilename: String
    ) {
        self.flightNumber = flightNumber
        self.originICAO = originICAO
        self.destinationICAO = destinationICAO
        self.aircraftType = aircraftType
        self.ofpDate = ofpDate
        self.ofpRelease = ofpRelease
        self.sourceFilename = sourceFilename
    }

    /// Copy the whitelisted identity fields out of a parsed header. Keeping this
    /// projection in the core is what guarantees the whitelist: the app hands over the
    /// header and a filename and cannot widen what gets stored.
    public init(header: OFPRawHeader, sourceFilename: String) {
        self.init(
            flightNumber: header.flightNumber,
            originICAO: header.departureIcao,
            destinationICAO: header.arrivalIcao,
            aircraftType: header.aircraftType,
            ofpDate: header.dateRaw,
            ofpRelease: header.ofpRelease,
            sourceFilename: sourceFilename
        )
    }
}
