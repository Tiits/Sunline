import Foundation
import Testing

@testable import SunlineCore

/// Guards the promise the bundled **sample** flight makes: it is the first thing a new user
/// sees, and it must resolve the same waypoints the real OFP **import** resolves — otherwise
/// it misrepresents the app.
///
/// This is the assertion whose absence let the two drift. The app's shipped sample data
/// (`Sunline/SampleData/lx19_ewr_zrh.json`) silently lost every `inbound_track_deg` value, so
/// `DeadReckoner` — which needs a bearing — placed nothing and BRADD showed "unresolved",
/// while the same flight imported from the PDF dead-reckoned it. A second, subtler gap: the
/// sample construction skipped ``CoincidentTimeSpreader``, so the sub-minute `TOD#1 → MANAG`
/// leg stayed tied and MANAG could not be reckoned. Both are now caught here.
///
/// The test reads the **app's actual shipped fixture** by path (there is no app test target,
/// and guarding the file the user sees is the whole point) and rebuilds the sample plan the
/// way ``SampleFlightPlan`` does — spread then dead-reckon — then compares its resolution to
/// the OFP import pipeline (`OFPFlightPlanBuilder.deadReckonedFlightPlan`). Both are pure
/// Foundation; no simulator is involved.
@Suite("Sample/import parity")
struct SampleFixtureParityTests {

    // MARK: - The app's shipped sample plan (rebuilt the way SampleFlightPlan does)

    private struct SampleFixture: Decodable {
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

    /// Locate the repo root from this source file's compile-time path, independent of the
    /// working directory `swift test` runs in.
    private static func repoRoot() -> URL {
        var url = URL(fileURLWithPath: #filePath)
        while url.pathComponents.count > 1 {
            let parent = url.deletingLastPathComponent()
            if parent.lastPathComponent == "Packages" {
                return parent.deletingLastPathComponent()
            }
            url = parent
        }
        fatalError("could not locate repo root from \(#filePath)")
    }

    /// The app-bundled sample data — the exact file a fresh launch loads.
    private static var appSampleFixtureURL: URL {
        repoRoot().appendingPathComponent("Sunline/SampleData/lx19_ewr_zrh.json")
    }

    /// Rebuild the sample plan exactly as `SampleFlightPlan.lx19()` does: map airborne rows,
    /// spread coincident whole-minute times, build, then dead-reckon.
    private static func sampleForPlan() throws -> FlightPlan {
        let url = appSampleFixtureURL
        try #require(
            FileManager.default.fileExists(atPath: url.path),
            "app sample fixture missing at \(url.path)")
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let fixture = try decoder.decode(SampleFixture.self, from: try Data(contentsOf: url))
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
                inboundLegIsProcedure: OFPProcedureLeg.isProcedure(row.airwayRaw))
        }
        let (spread, _) = try CoincidentTimeSpreader.spread(waypoints)
        let plan = try FlightPlan(name: "LX19", anchor: Date(), waypoints: spread)
        return try DeadReckoner().resolve(plan).plan
    }

    // MARK: - The OFP import plan (the pipeline OFPImportService runs)

    private static func fixtureURL(_ name: String, _ ext: String) -> URL {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: name, withExtension: ext)!
    }

    private static func importForPlan() throws -> FlightPlan {
        let positioned = try JSONDecoder().decode(
            PositionedDocument.self,
            from: try Data(contentsOf: fixtureURL("lx19_ofp.postext", "json")))
        let reconciled = try OFPReconciler().reconcile(
            try OFPParser.parse(positioned), resolver: BundledAirportTable())
        let takeoff = try #require(OFPFlightPlanBuilder.suggestedTakeoff(from: reconciled.header))
        return try OFPFlightPlanBuilder.deadReckonedFlightPlan(
            from: reconciled, takeoff: takeoff, name: "LX19"
        ).plan
    }

    // MARK: - Parity

    @Test("The bundled sample resolves the same waypoints the OFP import does")
    func sampleResolvesLikeImport() throws {
        let sample = try Self.sampleForPlan()
        let imported = try Self.importForPlan()

        // Same waypoints in the same order — the two paths describe one flight.
        #expect(sample.waypoints.map(\.id) == imported.waypoints.map(\.id))

        // The invariant that matters and that was violated: the same set of waypoints carries
        // a coordinate. (Provenance may differ — the reconciled fixture prints coordinates for
        // a few oceanic/terminal points the OFP import dead-reckons — but *resolution* must
        // agree.) A regression that strips the sample's track hints, or drops the spread step,
        // strands dead-reckoned fixes and fails here.
        let sampleResolved = Set(sample.waypoints.filter(\.isResolved).map(\.id))
        let importResolved = Set(imported.waypoints.filter(\.isResolved).map(\.id))
        #expect(sampleResolved == importResolved)
        #expect(sampleResolved.subtracting(importResolved).isEmpty)
        #expect(importResolved.subtracting(sampleResolved).isEmpty)

        // Both should fully resolve this flight; assert it outright so "resolves nothing" — the
        // exact symptom of the nulled tracks — cannot pass by both sides being equally empty.
        #expect(sampleResolved.count == sample.waypoints.count)
    }

    @Test("BRADD is dead-reckoned in the sample, as it is in the import")
    func braddIsDeadReckonedInBoth() throws {
        let sample = try Self.sampleForPlan()
        let imported = try Self.importForPlan()

        let sampleBradd = try #require(sample.waypoints.first { $0.id == "BRADD" })
        let importBradd = try #require(imported.waypoints.first { $0.id == "BRADD" })

        // The reported symptom: the sample showed BRADD "unresolved". It must be resolved and
        // marked dead-reckoned, matching the import.
        #expect(sampleBradd.isResolved)
        #expect(sampleBradd.provenance.coordinate == .derived)
        #expect(importBradd.provenance.coordinate == .derived)
    }

    @Test("MANAG resolves once the sub-minute leg is spread, matching the import")
    func manageResolvesViaSpread() throws {
        // MANAG shares TOD#1's quantised minute in the fixture; without CoincidentTimeSpreader
        // it cannot be dead-reckoned. This pins the second divergence the parity test caught.
        let sample = try Self.sampleForPlan()
        let manag = try #require(sample.waypoints.first { $0.id == "MANAG" })
        #expect(manag.isResolved)
        #expect(manag.provenance.coordinate == .derived)
    }
}
