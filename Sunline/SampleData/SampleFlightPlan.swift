import Foundation
import SunlineCore

/// SAMPLE DATA — scaffolding for the walking-skeleton checkpoint, **not** an import path.
///
/// Loads the one bundled reference flight plan (LX19, KEWR→LSZH) from
/// `lx19_ewr_zrh.json` — a copy of the reconciled fixture the `SolarEventFinder` tests
/// use — so a fresh launch reproduces the known transatlantic dawn. It does not parse a
/// PDF, but it **must resolve the same waypoints the OFP import does**: this is the first
/// thing a new user sees, so it applies the same construction the import applies —
/// sub-minute time spreading then dead reckoning — over the same data. That parity is
/// asserted in `SampleFixtureParityTests`; its absence let the bundled fixture silently
/// lose its `inbound_track_deg` values, which stranded every dead-reckoned fix.
///
/// The row → ``Waypoint`` mapping is a faithful copy of the loader in
/// `SolarEventFinderTests`. That duplication is intentional: it is a second,
/// independent path to the same `FlightPlan`, which is exactly what the acceptance
/// check cross-verifies.
enum SampleFlightPlan {

    /// The real LX19 takeoff (brake release): off-block 01:45Z + taxi-out 00:19 =
    /// 02:04:00Z on 2026-08-18. The app's default takeoff, matching the test anchor.
    static let lx19Takeoff: Date = {
        var components = DateComponents()
        components.year = 2026
        components.month = 8
        components.day = 18
        components.hour = 2
        components.minute = 4
        components.second = 0
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar.date(from: components)!
    }()

    /// Build the LX19 plan anchored at `takeoff`. Only airborne rows (those with a
    /// `ttm_raw`) enter the plan; gate/taxi rows are excluded, exactly as in the
    /// tests. Throws if the resource is missing or the plan fails validation.
    static func lx19(takeoff: Date = lx19Takeoff) throws -> FlightPlan {
        let fixture = try loadFixture()
        let waypoints = fixture.waypoints.compactMap { row -> Waypoint? in
            guard row.ttmRaw != nil, let minutes = row.elapsedMinutes else { return nil }
            let vertical: VerticalState
            switch row.flightLevel {
            case "GND":
                vertical = .ground(
                    elevationInMeters: (row.fieldElevationFt ?? 0) * VerticalState.metersPerFoot)
            case "CLB": vertical = .climbing
            case "DSC": vertical = .descending
            default: vertical = .level(Int(row.flightLevel.dropFirst(2))!)
            }
            let coordinate =
                (row.latitude != nil && row.longitude != nil)
                ? Coordinate(latitude: row.latitude!, longitude: row.longitude!) : nil
            return Waypoint(
                identifier: row.ident, coordinate: coordinate, elapsed: minutes * 60.0,
                vertical: vertical,
                legDistanceInMeters: row.legDistanceNm.map {
                    $0 * UnresolvedGap.metersPerNauticalMile
                },
                inboundTrackDegrees: row.inboundTrackDeg,
                inboundLegIsProcedure: OFPProcedureLeg.isProcedure(row.airwayRaw)
            )
        }
        // Recover sub-minute timing before building — the same step the OFP import runs
        // inside `OFPFlightPlanBuilder.flightPlan`. The source quantises TTM to the whole
        // minute, so a sub-minute leg (LX19's TOD#1 → MANAG, ~1 nm apart) prints one
        // shared minute on both ends. Left tied, MANAG cannot be dead-reckoned without
        // implying an infinite-ground-speed leg, so it would stay unresolved here while
        // the imported plan resolves it — the sample would understate what the app does.
        // See ``SunlineCore/CoincidentTimeSpreader``.
        let (spread, _) = try CoincidentTimeSpreader.spread(waypoints)
        let plan = try FlightPlan(name: "LX19", anchor: takeoff, waypoints: spread)
        // Dead-reckon the coordinate-less fixes (Part 2b): the map shows resolved
        // points and the event cards' gap warnings become magnitude-gated. Derived
        // coordinates are marked as such, so a re-import would merge, not overwrite.
        return try DeadReckoner().resolve(plan).plan
    }

    // MARK: - Fixture decoding (mirrors the test loader)

    private struct Fixture: Decodable {
        struct Row: Decodable {
            let ident: String
            let airwayRaw: String?
            let legDistanceNm: Double?
            let inboundTrackDeg: Double?
            let flightLevel: String
            let fieldElevationFt: Double?
            let ttmRaw: String?
            let elapsedMinutes: Double?
            let latitude: Double?
            let longitude: Double?
        }
        let waypoints: [Row]
    }

    private static func loadFixture() throws -> Fixture {
        guard let url = Bundle.main.url(forResource: "lx19_ewr_zrh", withExtension: "json") else {
            throw SampleDataError.resourceMissing("lx19_ewr_zrh.json")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(Fixture.self, from: try Data(contentsOf: url))
    }

    enum SampleDataError: Error, CustomStringConvertible {
        case resourceMissing(String)
        var description: String {
            switch self {
            case .resourceMissing(let name):
                return "Sample data \(name) is missing from the app bundle."
            }
        }
    }
}
