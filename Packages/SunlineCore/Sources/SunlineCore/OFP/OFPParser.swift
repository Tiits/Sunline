import Foundation

/// Parses positioned OFP text into a faithful ``OFPRawDocument`` — the Part 1
/// product. It transcribes what is printed and nothing more: no oceanic
/// decoding, no terminal resolution, no ground reclassification, no dead
/// reckoning, no `FlightPlan`. Those are Part 2.
public enum OFPParser {

    /// Parse a whole positioned document into raw rows + header + free-text.
    public static func parse(_ document: PositionedDocument) throws -> OFPRawDocument {
        let mainRoute = try OFPTableLocator.locateMainRoute(in: document)
        let waypoints = OFPRowParser.parseRows(mainRoute)
        let parsedHeader = OFPHeaderParser.parse(document)
        return OFPRawDocument(
            header: parsedHeader.header,
            waypoints: waypoints,
            routeSummary: parsedHeader.routeSummary,
            atcFlightPlan: parsedHeader.atcFlightPlan
        )
    }

    /// The block-time self-consistency identity, in `H.MM` minutes:
    /// `taxi out + trip + taxi in == estimated block`.
    ///
    /// This is the strongest available check that `H.MM` parsing is right,
    /// because the figure is **redundant** — the OFP prints the estimated block
    /// (`07.08`) and also its three components, and they must agree. The trip
    /// component is taken independently as the last airborne row's TTM (the
    /// arrival runway row), not from a fuel box.
    public struct BlockTimeIdentity: Sendable, Equatable {
        public var taxiOutMinutes: Int
        public var tripMinutes: Int
        public var taxiInMinutes: Int
        public var blockMinutes: Int
        public var holds: Bool { taxiOutMinutes + tripMinutes + taxiInMinutes == blockMinutes }
    }

    /// Compute the identity from a parsed document, or `nil` if any of the four
    /// figures is missing or malformed.
    public static func blockTimeIdentity(_ document: OFPRawDocument) -> BlockTimeIdentity? {
        guard
            let taxiOut = document.header.taxiOutRaw.flatMap(OFPFieldScalars.ttmMinutes),
            let taxiIn = document.header.taxiInRaw.flatMap(OFPFieldScalars.ttmMinutes),
            let blockRaw = document.header.estimatedBlock?.block,
            let block = OFPFieldScalars.ttmMinutes(blockRaw),
            let tripRaw = lastAirborneTTM(document.waypoints),
            let trip = OFPFieldScalars.ttmMinutes(tripRaw)
        else { return nil }
        return BlockTimeIdentity(
            taxiOutMinutes: taxiOut,
            tripMinutes: trip,
            taxiInMinutes: taxiIn,
            blockMinutes: block
        )
    }

    /// The last (arrival-runway) row's TTM — the trip time.
    private static func lastAirborneTTM(_ rows: [OFPRawWaypointRow]) -> String? {
        rows.last(where: { $0.ttmRaw != nil })?.ttmRaw
    }
}
