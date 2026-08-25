import Foundation
import Testing

@testable import SunlineCore

/// Validation of `FlightPlan` against a hand-transcribed real OFP (Swiss LX19,
/// KEWR→LSZH, A333, 18 Aug 2026) plus synthetic degenerate cases.
///
/// Following the CLAUDE.md discipline: the round-trip, re-anchor and boundary
/// tests carry **machine-precision** bounds because they must hold exactly (the
/// plan is anchored at the Core Data reference epoch so `anchor + elapsed`
/// arithmetic is exact — see `referenceAnchor`). The continuity and gap tests
/// **measure first** and bound just above the measured floor, with the mechanism
/// named beside each bound.
@Suite("FlightPlan")
struct FlightPlanTests {
    private static let geodesy = SphericalGeodesy()

    /// Anchoring at the reference epoch (`timeIntervalSinceReferenceDate == 0`)
    /// makes `anchor + elapsed` and its inverse exact for the elapsed magnitudes
    /// here (≤ 24 300 s), so round-trip/boundary assertions can be exact rather
    /// than "within a Date ULP". A wall-clock anchor near 2026 has ~1e-7 s
    /// resolution; that regime is checked separately in `roundTripAtWallClockAnchor`.
    private static let referenceAnchor = Date(timeIntervalSinceReferenceDate: 0)

    // MARK: - Fixture model (faithful OFP transcription; nulls preserved)

    private struct Fixture: Decodable {
        struct Row: Decodable {
            let ident: String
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

    private static let fixture: Fixture = {
        guard
            let url = Bundle.module.url(
                forResource: "lx19_ewr_zrh", withExtension: "json", subdirectory: "Fixtures")
                ?? Bundle.module.url(forResource: "lx19_ewr_zrh", withExtension: "json")
        else {
            fatalError("lx19_ewr_zrh.json fixture not found in test bundle")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        // swift-format-ignore
        return try! decoder.decode(Fixture.self, from: try! Data(contentsOf: url))
    }()

    /// The domain waypoints: rows with a printed TTM (the runway-to-runway airborne
    /// window); the null-TTM gate/taxi rows are excluded, per the fixture schema.
    private static func referenceWaypoints() -> [Waypoint] {
        fixture.waypoints.compactMap { row -> Waypoint? in
            guard row.ttmRaw != nil, let minutes = row.elapsedMinutes else { return nil }
            let vertical: VerticalState
            switch row.flightLevel {
            case "GND":
                vertical = .ground(
                    elevationInMeters: (row.fieldElevationFt ?? 0) * VerticalState.metersPerFoot)
            case "CLB": vertical = .climbing
            case "DSC": vertical = .descending
            default:  // "FLxxx"
                vertical = .level(Int(row.flightLevel.dropFirst(2))!)
            }
            let coordinate =
                (row.latitude != nil && row.longitude != nil)
                ? Coordinate(latitude: row.latitude!, longitude: row.longitude!) : nil
            return Waypoint(
                identifier: row.ident,
                coordinate: coordinate,
                elapsed: minutes * 60.0,
                vertical: vertical,
                legDistanceInMeters: row.legDistanceNm.map {
                    $0 * UnresolvedGap.metersPerNauticalMile
                },
                inboundTrackDegrees: row.inboundTrackDeg
            )
        }
    }

    private static func referencePlan(anchor: Date = referenceAnchor) throws -> FlightPlan {
        try FlightPlan(name: "LX19", anchor: anchor, waypoints: referenceWaypoints())
    }

    // MARK: - Smoke: vertical state

    @Test("Vertical states convert to the expected known altitudes")
    func verticalStateAltitudes() {
        #expect(abs(VerticalState.level(350).knownAltitudeInMeters! - 10_668.0) < 1e-9)
        #expect(
            abs(VerticalState.ground(elevationInMeters: 5.4864).knownAltitudeInMeters! - 5.4864)
                < 1e-12)
        #expect(VerticalState.climbing.knownAltitudeInMeters == nil)
        #expect(VerticalState.descending.knownAltitudeInMeters == nil)
    }

    // MARK: - Construction

    @Test("The reference plan builds and has the expected shape")
    func referencePlanShape() throws {
        let plan = try Self.referencePlan()
        let resolved = plan.waypoints.filter(\.isResolved)
        // 37 airborne rows (seq 2..38); 17 carry coordinates (13 printed + the 4
        // decoded oceanic designators H4750/4940N/5130N/H5220).
        #expect(plan.waypoints.count == 37)
        #expect(resolved.count == 17)
        #expect(plan.departure?.identifier == "KEWR22R")
        #expect(plan.arrival?.identifier == "LSZH14")
        #expect(plan.departure?.isResolved == true)
        #expect(plan.arrival?.isResolved == true)
    }

    // MARK: - Round-trip (machine precision)

    @Test("state(at:) returns each waypoint's own coordinate and altitude exactly")
    func roundTripAtWaypointTimes() throws {
        let plan = try Self.referencePlan()
        for waypoint in plan.waypoints {
            let date = plan.anchor.addingTimeInterval(waypoint.elapsed)
            guard let state = plan.state(at: date) else {
                Issue.record("no state at \(waypoint.identifier)")
                continue
            }
            if let coordinate = waypoint.coordinate {
                // Exact: the query lands on a leg endpoint (fraction 0 or 1), which
                // Geo returns verbatim, and the anchor arithmetic is exact.
                #expect(state.coordinate.latitude == coordinate.latitude)
                #expect(state.coordinate.longitude == coordinate.longitude)
            }
            if let altitude = waypoint.vertical.knownAltitudeInMeters {
                #expect(state.altitudeInMeters == altitude)
            }
        }
    }

    // MARK: - Monotonic progress

    @Test("Distance from the origin increases monotonically along a dense sweep")
    func monotonicProgressFromOrigin() throws {
        let plan = try Self.referencePlan()
        let origin = plan.departure!.coordinate!
        let steps = 4000
        let span = plan.waypoints.last!.elapsed - plan.waypoints.first!.elapsed

        var previous = 0.0
        var worstBackStep = 0.0
        for step in 0...steps {
            let elapsed = span * Double(step) / Double(steps)
            let state = plan.state(at: plan.anchor.addingTimeInterval(elapsed))!
            let distance = Self.geodesy.distance(from: origin, to: state.coordinate)
            worstBackStep = max(worstBackStep, previous - distance)
            previous = distance
        }
        print(
            "[FlightPlan] monotonic progress: worst backward step = \(String(format: "%.4f", worstBackStep)) m over \(steps) samples"
        )
        // Eastbound transatlantic: distance from origin is strictly increasing; the
        // only permissible negative step is floating-point noise.
        #expect(worstBackStep < 1e-6)
    }

    // MARK: - Continuity across waypoint boundaries

    @Test("Position, altitude and track are continuous across each waypoint boundary")
    func continuityAcrossBoundaries() throws {
        let plan = try Self.referencePlan()
        let dt = 1.0  // seconds either side

        // A boundary is a *leg* boundary when its time coincides with a resolved
        // anchor — where the position leg (and so the track) may legitimately step
        // by a real course change. This is by *time*, not by the waypoint's own
        // isResolved flag: MANAG shares TOD's exact timestamp, so it sits on the
        // resolved TOD boundary though it is itself unresolved.
        let resolvedTimes = Set(plan.waypoints.filter(\.isResolved).map(\.elapsed))

        var maxPositionHalfStep = 0.0  // metres, one side of the boundary
        var maxAltitudeHalfStep = 0.0  // metres
        var maxInteriorTrackStep = 0.0  // degrees, within one leg (must be smooth)
        var maxLegBoundaryTurn = 0.0  // degrees, a real course change

        for waypoint in plan.waypoints.dropFirst().dropLast() {
            let time = plan.anchor.addingTimeInterval(waypoint.elapsed)
            guard let before = plan.state(at: time.addingTimeInterval(-dt)),
                let here = plan.state(at: time),
                let after = plan.state(at: time.addingTimeInterval(dt))
            else { continue }
            // Continuity through the boundary point: each half-step is ordinary
            // motion, with no jump on either side.
            maxPositionHalfStep = max(
                maxPositionHalfStep,
                Self.geodesy.distance(from: before.coordinate, to: here.coordinate),
                Self.geodesy.distance(from: here.coordinate, to: after.coordinate))
            maxAltitudeHalfStep = max(
                maxAltitudeHalfStep,
                abs(here.altitudeInMeters - before.altitudeInMeters),
                abs(after.altitudeInMeters - here.altitudeInMeters))
            let trackStep = abs(signedAngleDifference(after.trackDegrees, before.trackDegrees))
            if resolvedTimes.contains(waypoint.elapsed) {
                maxLegBoundaryTurn = max(maxLegBoundaryTurn, trackStep)
            } else {
                maxInteriorTrackStep = max(maxInteriorTrackStep, trackStep)
            }
        }
        print(
            """
            [FlightPlan] continuity (±\(Int(dt)) s):
              position half-step  max=\(String(format: "%.4f", maxPositionHalfStep)) m
              altitude half-step  max=\(String(format: "%.4f", maxAltitudeHalfStep)) m
              track step within a leg   max=\(String(format: "%.4f", maxInteriorTrackStep))°
              track turn at a leg bdy   max=\(String(format: "%.4f", maxLegBoundaryTurn))°
            """
        )
        // Position and altitude are continuous through every boundary: each
        // half-step is ~1 s of motion. Ground speed ≲ 300 m/s (≈580 kn in the
        // jetstream) ⇒ ≲ 300 m; descent rate ≲ 8 m/s ⇒ ≲ 8 m. Measured floors
        // 289.30 m and 7.64 m.
        #expect(maxPositionHalfStep < 320.0)
        #expect(maxAltitudeHalfStep < 10.0)
        // Within a leg the track drifts smoothly over 2 s — no discontinuity.
        // Measured floor 0.0065°.
        #expect(maxInteriorTrackStep < 0.02)
        // At a leg boundary the track steps by the real inter-leg course change,
        // not a model artifact; bound only to catch a gross reversed-leg bug
        // (~180°). Measured max real turn 10.33° (the descent turn at TOD).
        //
        // Source-precision caveat (record, don't fix): OFP coordinates are printed
        // to 0.1 arcminute (~90 m), so on legs of a few nm the derived track carries
        // several degrees of quantisation error — the 10.33° turn is real but
        // trustworthy only to ≈ ±3°. Likewise TTM is 1-minute, so derived ground
        // speed is meaningless on short legs. A later feature must not present
        // either number to that false precision.
        #expect(maxLegBoundaryTurn < 30.0)
    }

    // MARK: - Re-anchoring

    @Test("Re-anchoring shifts every event time by exactly the interval and nothing else")
    func reAnchoringIsExactShift() throws {
        let plan = try Self.referencePlan()
        let delta = 5400.0  // a 90-minute departure delay
        let shifted = plan.reAnchored(by: delta)

        // Event times shift by exactly the interval — anchor + elapsed is one add.
        #expect(shifted.startTime == plan.startTime.addingTimeInterval(delta))
        #expect(shifted.endTime == plan.endTime.addingTimeInterval(delta))
        for (before, after) in zip(plan.waypoints, shifted.waypoints) {
            #expect(before.elapsed == after.elapsed)  // stored timing is untouched
        }

        // The position-versus-elapsed relationship is preserved to floating-point
        // precision. It is *not* bit-identical: state(at:) recovers elapsed via
        // date.timeIntervalSince(anchor), whose ~1-ULP rounding depends on the
        // anchor magnitude, so a shifted anchor recovers the same elapsed only to a
        // ULP. That is the sole difference — measured below, bounded just above it.
        var maxCoordGap = 0.0  // metres
        var maxAltitudeGap = 0.0  // metres
        var maxTrackGap = 0.0  // degrees
        let span = plan.waypoints.last!.elapsed - plan.waypoints.first!.elapsed
        for step in 0...500 {
            let elapsed = span * Double(step) / 500.0
            let original = plan.state(at: plan.anchor.addingTimeInterval(elapsed))!
            let moved = shifted.state(at: shifted.anchor.addingTimeInterval(elapsed))!
            maxCoordGap = max(
                maxCoordGap, Self.geodesy.distance(from: moved.coordinate, to: original.coordinate))
            maxAltitudeGap = max(
                maxAltitudeGap, abs(moved.altitudeInMeters - original.altitudeInMeters))
            maxTrackGap = max(
                maxTrackGap, abs(signedAngleDifference(moved.trackDegrees, original.trackDegrees)))
            #expect(moved.unresolvedGapID == original.unresolvedGapID)  // discrete: exact
        }
        print(
            "[FlightPlan] re-anchor invariance: coord max=\(String(format: "%.3e", maxCoordGap)) m  "
                + "alt max=\(String(format: "%.3e", maxAltitudeGap)) m  "
                + "track max=\(String(format: "%.3e", maxTrackGap))°")
        // Measured floors 2.77e-9 m, 3.64e-12 m, 2.84e-14°. Bounds sit a couple of
        // orders above — these are ULP-scale and this suite also runs on Linux CI,
        // whose libm can shift the last bits; the headroom guards that, while the
        // bounds stay far below anything a real relationship change could produce.
        #expect(maxCoordGap < 1e-6)
        #expect(maxAltitudeGap < 1e-8)
        #expect(maxTrackGap < 1e-9)
    }

    @Test("Round-trip holds at a realistic wall-clock anchor within Date resolution")
    func roundTripAtWallClockAnchor() throws {
        // 2026-08-18T02:04Z ≈ takeoff (off-block 01:45Z + 19 min taxi).
        let anchor = Date(timeIntervalSince1970: 1_786_000_000)
        let plan = try Self.referencePlan(anchor: anchor)
        var worst = 0.0  // metres
        for waypoint in plan.waypoints where waypoint.isResolved {
            let state = plan.state(at: anchor.addingTimeInterval(waypoint.elapsed))!
            worst = max(
                worst, Self.geodesy.distance(from: state.coordinate, to: waypoint.coordinate!))
        }
        print(
            "[FlightPlan] wall-clock round-trip: worst position error = \(String(format: "%.3e", worst)) m"
        )
        // Date near 2026 resolves to ~1e-7 s, so anchor+elapsed−anchor loses ~1e-7 s;
        // over a ~1000 s leg that is a fraction error ~1e-10, i.e. sub-millimetre.
        #expect(worst < 1e-3)
    }

    // MARK: - Boundaries

    @Test("The window is inclusive at both ends and nil one nanosecond outside")
    func windowBoundaries() throws {
        let plan = try Self.referencePlan()
        #expect(plan.state(at: plan.startTime) != nil)
        #expect(plan.state(at: plan.endTime) != nil)
        // 1 ns is exactly representable at the reference epoch for these magnitudes.
        let oneNanosecond = 1e-9
        #expect(plan.state(at: plan.startTime.addingTimeInterval(-oneNanosecond)) == nil)
        #expect(plan.state(at: plan.endTime.addingTimeInterval(oneNanosecond)) == nil)
    }

    // MARK: - Unresolved gaps and their bounds

    @Test("Unresolved-gap bounds match the fixture and are reported in solar-error terms")
    func unresolvedGapBounds() throws {
        let plan = try Self.referencePlan()
        let gaps = plan.unresolvedGaps()
        let nm = UnresolvedGap.metersPerNauticalMile

        print("[FlightPlan] unresolved gaps (\(gaps.count)):")
        for gap in gaps {
            let boundNm = gap.maxDeviationInNauticalMiles
            // nm / 60 ≈ worst-case induced solar-elevation error in degrees.
            print(
                "  \(gap.id.padding(toLength: 18, withPad: " ", startingAt: 0)) "
                    + "L=\(String(format: "%6.1f", gap.pathLengthInMeters / nm)) nm  "
                    + "D=\(String(format: "%6.1f", gap.directDistanceInMeters / nm)) nm  "
                    + "bound=\(String(format: "%5.1f", boundNm)) nm  "
                    + "(≈\(String(format: "%.2f", boundNm / 60.0))° solar)")
        }

        func gap(_ id: String) -> UnresolvedGap {
            guard let match = gaps.first(where: { $0.id == id }) else {
                Issue.record("gap \(id) not found")
                fatalError()
            }
            return match
        }

        // Not every gap is consistent, and that is correct: two near-straight legs
        // (TOC→TOC#1, ETP4→EXIT1) have summed whole-nm OFP leg distances a few
        // tenths below the sphere geodesic between their endpoints, so L < D and the
        // bound clamps to 0 with isConsistent=false. That is the documented
        // rounding case, not a bug — the real deviation on a near-straight leg is
        // genuinely near zero. The consequential gaps below all satisfy L ≥ D.
        let clamped = gaps.filter { !$0.isConsistent }.map(\.id)
        print("[FlightPlan] gaps clamped (L<D, near-straight rounding): \(clamped)")

        // The three the design called out, measured against the fixture.
        let departure = gap("KEWR22R→TOC")
        let europe = gap("TOC#2→TOD#1")
        let arrival = gap("ETP6→LSZH14")
        #expect(departure.isConsistent && europe.isConsistent && arrival.isConsistent)
        #expect(abs(departure.maxDeviationInNauticalMiles - 17.3) < 1.0)
        #expect(abs(europe.maxDeviationInNauticalMiles - 97.6) < 2.0)
        #expect(abs(arrival.maxDeviationInNauticalMiles - 22.1) < 2.0)
        // …in units the event finder cares about: nm / 60 ≈ degrees of solar error.
        #expect(abs(europe.maxDeviationInNauticalMiles / 60.0 - 1.63) < 0.1)
        // Spanned points are the coordinate-less fixes, in order.
        #expect(departure.spannedIdentifiers == ["MERIT", "HFD", "PUT"])
        #expect(arrival.spannedIdentifiers == ["PEVIT", "BLM"])
    }

    @Test("A state inside a gap references it; a state on a direct leg does not")
    func stateReferencesItsGap() throws {
        let plan = try Self.referencePlan()
        // 15 min in: inside the departure gap (KEWR22R→TOC, spans MERIT/HFD/PUT).
        let inGap = plan.state(at: plan.anchor.addingTimeInterval(15 * 60))!
        #expect(inGap.unresolvedGapID == "KEWR22R→TOC")
        let gap = plan.unresolvedGap(for: inGap)
        #expect(gap?.spannedIdentifiers == ["MERIT", "HFD", "PUT"])

        // ~101 min in: the FUEL CHECK→TOD leg is directly resolved-to-resolved.
        let onDirectLeg = plan.state(at: plan.anchor.addingTimeInterval(101 * 60))!
        #expect(onDirectLeg.unresolvedGapID == nil)
        #expect(plan.unresolvedGap(for: onDirectLeg) == nil)
    }

    @Test("An inconsistent gap (L < D) clamps to zero and is flagged")
    func inconsistentGapClamps() throws {
        // Two resolved endpoints 60 nm apart, with an unresolved middle whose summed
        // leg distances are only 40 nm — impossible, so the bound clamps to 0.
        let waypoints = [
            Waypoint(
                identifier: "A", coordinate: Coordinate(latitude: 0, longitude: 0),
                elapsed: 0, vertical: .ground(elevationInMeters: 0)),
            Waypoint(
                identifier: "M", coordinate: nil, elapsed: 600, vertical: .climbing,
                legDistanceInMeters: 20 * UnresolvedGap.metersPerNauticalMile),
            Waypoint(
                identifier: "B", coordinate: Coordinate(latitude: 0, longitude: 1),
                elapsed: 1200, vertical: .ground(elevationInMeters: 0),
                legDistanceInMeters: 20 * UnresolvedGap.metersPerNauticalMile),
        ]
        let plan = try FlightPlan(anchor: Self.referenceAnchor, waypoints: waypoints)
        let gap = plan.unresolvedGaps().first!
        #expect(gap.isConsistent == false)
        #expect(gap.maxDeviationInMeters == 0.0)
    }

    // MARK: - Identity and provenance

    @Test("Repeated identifiers are disambiguated by occurrence")
    func repeatedIdentifiersGetStableIds() throws {
        let plan = try Self.referencePlan()
        let tocs = plan.waypoints.filter { $0.identifier == "TOC" }
        #expect(tocs.map(\.id) == ["TOC", "TOC#1", "TOC#2"])
        // All ids are unique across the plan.
        let ids = plan.waypoints.map(\.id)
        #expect(Set(ids).count == ids.count)
    }

    @Test("Imported waypoints default to imported provenance")
    func provenanceDefaultsToImported() throws {
        let plan = try Self.referencePlan()
        #expect(plan.waypoints.allSatisfy { $0.provenance.coordinate == .imported })
    }

    // MARK: - Editing through validation

    @Test("Resolving a waypoint tightens the gap and round-trips at its position")
    func replacingResolvesAGap() throws {
        let plan = try Self.referencePlan()
        let beforeGaps = plan.unresolvedGaps().count

        // Give MERIT a coordinate on the KEWR22R→TOC chord at its own time fraction.
        var merit = plan.waypoints.first { $0.identifier == "MERIT" }!
        let departure = plan.departure!.coordinate!
        let firstTOC = plan.waypoints.first { $0.identifier == "TOC" }!.coordinate!
        let fraction = merit.elapsed / plan.waypoints.first { $0.identifier == "TOC" }!.elapsed
        merit.coordinate = Self.geodesy.interpolate(
            from: departure, to: firstTOC, fraction: fraction)
        merit.provenance.coordinate = .userEntered

        let edited = try plan.replacingWaypoint(id: "MERIT", with: merit)
        // MERIT is now a position anchor, so the single departure gap is split:
        // KEWR22R→MERIT (direct) and MERIT→TOC (spans HFD, PUT).
        #expect(edited.unresolvedGaps().count == beforeGaps)  // one gap replaced by one gap
        #expect(edited.unresolvedGaps().contains { $0.id == "MERIT→TOC" })
        #expect(!edited.unresolvedGaps().contains { $0.id == "KEWR22R→TOC" })
        // State at MERIT's time now returns MERIT exactly (position resolved).
        let atMerit = edited.state(at: edited.anchor.addingTimeInterval(merit.elapsed))!
        #expect(atMerit.coordinate.latitude == merit.coordinate!.latitude)
        // Inside the now-direct KEWR22R→MERIT leg (6 min in) there is no gap.
        let onDirectLeg = edited.state(at: edited.anchor.addingTimeInterval(6 * 60))!
        #expect(onDirectLeg.unresolvedGapID == nil)
    }

    @Test("replacingWaypoint rejects an unknown id and an invalidating edit")
    func replacingRejectsBadEdits() throws {
        let plan = try Self.referencePlan()
        #expect(throws: FlightPlanError.waypointNotFound(id: "NOPE")) {
            try plan.replacingWaypoint(
                id: "NOPE",
                with: Waypoint(identifier: "NOPE", elapsed: 0, vertical: .climbing))
        }
        // Push BRADD's time before its predecessor's ⇒ elapsedDecreased.
        var bradd = plan.waypoints.first { $0.identifier == "BRADD" }!
        bradd.elapsed = 0
        #expect(throws: FlightPlanError.self) {
            try plan.replacingWaypoint(id: "BRADD", with: bradd)
        }
    }

    // MARK: - Permitted elapsed bounds (the editor's valid range)

    @Test("A resolved waypoint's bounds exclude both flanking resolved times")
    func permittedBoundsExcludeResolvedNeighbours() throws {
        let plan = try Self.referencePlan()
        // FUEL CHECK (resolved, FL390) sits between TOC#2 (resolved, 49 min) and TOD
        // (resolved, 118 min). Both neighbours are resolved, so both bounds are open —
        // a hand-edited tie with either is a zero-duration leg the import spreader will
        // not rescue.
        let bounds = try #require(plan.permittedElapsedBounds(forWaypointID: "FUEL CHECK"))
        #expect(try #require(bounds.lower) == 49.0 * 60)  // TOC#1
        #expect(bounds.lowerInclusive == false)
        #expect(try #require(bounds.upper) == 118.0 * 60)  // TOD
        #expect(bounds.upperInclusive == false)
        // The open ends are rejected; strictly inside is allowed.
        #expect(!bounds.contains(49 * 60))
        #expect(!bounds.contains(118 * 60))
        #expect(bounds.contains(84 * 60))
    }

    @Test("An unresolved waypoint may share a time with an unresolved neighbour")
    func permittedBoundsAllowUnresolvedTie() throws {
        let plan = try Self.referencePlan()
        // MERIT (unresolved) lies between KEWR22R (resolved, 0 min) and HFD
        // (unresolved, 17 min). MERIT itself is unresolved, so neither the zero-
        // duration guard applies: both bounds are inclusive (monotonicity only).
        let bounds = try #require(plan.permittedElapsedBounds(forWaypointID: "MERIT"))
        #expect(try #require(bounds.lower) == 0.0)
        #expect(bounds.lowerInclusive == true)
        #expect(try #require(bounds.upper) == 17.0 * 60)
        #expect(bounds.upperInclusive == true)
        #expect(bounds.contains(17.0 * 60))  // may tie the unresolved HFD

        // But the *same slot* resolved (the editor is also giving MERIT a coordinate)
        // closes the lower bound: KEWR22R is the nearest resolved point below and would
        // form a zero-duration leg at 0. The upper stays inclusive — HFD is unresolved.
        let ifResolved = try #require(
            plan.permittedElapsedBounds(forWaypointID: "MERIT", resolved: true))
        #expect(ifResolved.lowerInclusive == false)
        #expect(ifResolved.upperInclusive == true)
    }

    @Test("The terminals are unbounded on their outer side")
    func permittedBoundsTerminalsUnbounded() throws {
        let plan = try Self.referencePlan()
        let departure = try #require(plan.permittedElapsedBounds(forWaypointID: "KEWR22R"))
        #expect(departure.lower == nil)  // nothing before the departure
        #expect(try #require(departure.upper) == 12.0 * 60)  // MERIT, unresolved ⇒ inclusive
        #expect(departure.upperInclusive == true)
        let arrival = try #require(plan.permittedElapsedBounds(forWaypointID: "LSZH14"))
        #expect(arrival.upper == nil)  // nothing after the arrival
        #expect(plan.permittedElapsedBounds(forWaypointID: "NOPE") == nil)
    }

    // MARK: - Bulk elapsed shift (order-sensitive)

    /// A deliberately tight synthetic plan: three resolved cruise points one minute
    /// apart, so any shift larger than a minute makes a naive forward application of a
    /// positive shift collide at the very first step.
    private static func tightPlan() throws -> FlightPlan {
        let waypoints = [
            Waypoint(
                identifier: "A", coordinate: Coordinate(latitude: 0, longitude: 0),
                elapsed: 0, vertical: .ground(elevationInMeters: 0)),
            Waypoint(
                identifier: "B", coordinate: Coordinate(latitude: 0, longitude: 1),
                elapsed: 60, vertical: .level(300)),
            Waypoint(
                identifier: "C", coordinate: Coordinate(latitude: 0, longitude: 2),
                elapsed: 120, vertical: .level(300)),
            Waypoint(
                identifier: "D", coordinate: Coordinate(latitude: 0, longitude: 3),
                elapsed: 180, vertical: .ground(elevationInMeters: 0)),
        ]
        return try FlightPlan(anchor: referenceAnchor, waypoints: waypoints)
    }

    @Test("A positive shift of the tail applies last-first without colliding")
    func positiveShiftAppliesBackwards() throws {
        let plan = try Self.tightPlan()
        // Shift everything after A by +90 s — larger than the 60 s spacing, so a
        // forward application would tie B onto C at the first step. The method must
        // still succeed and land B/C/D at +90.
        let shifted = try plan.shiftingElapsed(afterWaypointID: "A", by: 90)
        let byID = Dictionary(uniqueKeysWithValues: shifted.waypoints.map { ($0.id, $0) })
        #expect(byID["A"]!.elapsed == 0)  // the anchor waypoint is untouched
        #expect(byID["B"]!.elapsed == 150)
        #expect(byID["C"]!.elapsed == 210)
        #expect(byID["D"]!.elapsed == 270)
        // Shifted fields are marked user-entered; the untouched anchor is not.
        #expect(byID["B"]!.provenance.elapsed == .userEntered)
        #expect(byID["A"]!.provenance.elapsed == .imported)
    }

    @Test("A negative shift of the tail applies first-last without colliding")
    func negativeShiftAppliesForwards() throws {
        let plan = try Self.tightPlan()
        // Shift everything after B earlier by 30 s. C→90, D→150; both still ordered.
        let shifted = try plan.shiftingElapsed(afterWaypointID: "B", by: -30)
        let byID = Dictionary(uniqueKeysWithValues: shifted.waypoints.map { ($0.id, $0) })
        #expect(byID["A"]!.elapsed == 0)
        #expect(byID["B"]!.elapsed == 60)  // B is the anchor here, untouched
        #expect(byID["C"]!.elapsed == 90)
        #expect(byID["D"]!.elapsed == 150)
    }

    @Test("Shifting the LX19 tail by a quarter hour keeps every relationship intact")
    func bulkShiftIsMonotonicOnReferencePlan() throws {
        let plan = try Self.referencePlan()
        let anchorID = "H4750"  // a mid-ocean resolved fix
        let after = plan.waypoints.drop(while: { $0.id != anchorID }).dropFirst()
        let shifted = try plan.shiftingElapsed(afterWaypointID: anchorID, by: 15 * 60)
        // Every waypoint after the anchor moved by exactly +15:00; nothing before did.
        var reached = false
        for (before, now) in zip(plan.waypoints, shifted.waypoints) {
            #expect(before.id == now.id)
            if before.id == anchorID {
                reached = true
                #expect(now.elapsed == before.elapsed)
            } else if reached {
                #expect(now.elapsed == before.elapsed + 15 * 60)
            } else {
                #expect(now.elapsed == before.elapsed)
            }
        }
        #expect(after.isEmpty == false)
        // The result is a valid plan (it constructed without throwing) and stays ordered.
        #expect(
            zip(shifted.waypoints, shifted.waypoints.dropFirst()).allSatisfy {
                $0.elapsed <= $1.elapsed
            })
    }

    @Test("A zero shift is a no-op and an unknown anchor throws")
    func bulkShiftEdgeCases() throws {
        let plan = try Self.tightPlan()
        #expect(try plan.shiftingElapsed(afterWaypointID: "A", by: 0) == plan)
        #expect(throws: FlightPlanError.waypointNotFound(id: "NOPE")) {
            try plan.shiftingElapsed(afterWaypointID: "NOPE", by: 60)
        }
    }

    // MARK: - Degenerate cases

    @Test("A single waypoint is rejected")
    func singleWaypointRejected() {
        let only = Waypoint(
            identifier: "A", coordinate: Coordinate(latitude: 0, longitude: 0),
            elapsed: 0, vertical: .ground(elevationInMeters: 0))
        #expect(throws: FlightPlanError.tooFewWaypoints(count: 1)) {
            try FlightPlan(anchor: Self.referenceAnchor, waypoints: [only])
        }
    }

    @Test("A duplicated coordinate is a zero-length leg and is rejected")
    func duplicatedCoordinateRejected() {
        let point = Coordinate(latitude: 45, longitude: 45)
        let waypoints = [
            Waypoint(
                identifier: "A", coordinate: point, elapsed: 0,
                vertical: .ground(elevationInMeters: 0)),
            Waypoint(
                identifier: "B", coordinate: point, elapsed: 600,
                vertical: .ground(elevationInMeters: 0)),
        ]
        #expect(throws: FlightPlanError.zeroLengthLeg(atIndex: 1)) {
            try FlightPlan(anchor: Self.referenceAnchor, waypoints: waypoints)
        }
    }

    @Test("Distinct coordinates at the same time are a zero-duration leg and rejected")
    func duplicatedTimeRejected() {
        let waypoints = [
            Waypoint(
                identifier: "A", coordinate: Coordinate(latitude: 0, longitude: 0), elapsed: 0,
                vertical: .ground(elevationInMeters: 0)),
            Waypoint(
                identifier: "B", coordinate: Coordinate(latitude: 0, longitude: 1), elapsed: 0,
                vertical: .ground(elevationInMeters: 0)),
        ]
        #expect(throws: FlightPlanError.zeroDurationBetweenDistinctCoordinates(atIndex: 1)) {
            try FlightPlan(anchor: Self.referenceAnchor, waypoints: waypoints)
        }
    }

    @Test("An unresolved terminal is rejected")
    func unresolvedTerminalRejected() {
        let waypoints = [
            Waypoint(identifier: "A", coordinate: nil, elapsed: 0, vertical: .climbing),
            Waypoint(
                identifier: "B", coordinate: Coordinate(latitude: 0, longitude: 1), elapsed: 600,
                vertical: .ground(elevationInMeters: 0)),
        ]
        #expect(throws: FlightPlanError.unresolvedTerminal(.departure)) {
            try FlightPlan(anchor: Self.referenceAnchor, waypoints: waypoints)
        }
    }

    @Test("A plan with no known altitude is rejected")
    func noKnownAltitudeRejected() {
        let waypoints = [
            Waypoint(
                identifier: "A", coordinate: Coordinate(latitude: 0, longitude: 0), elapsed: 0,
                vertical: .climbing),
            Waypoint(
                identifier: "B", coordinate: Coordinate(latitude: 0, longitude: 1), elapsed: 600,
                vertical: .descending),
        ]
        #expect(throws: FlightPlanError.noKnownAltitude) {
            try FlightPlan(anchor: Self.referenceAnchor, waypoints: waypoints)
        }
    }

    // MARK: - Codable

    @Test("A plan survives an encode/decode round-trip through validation")
    func codableRoundTrip() throws {
        let plan = try Self.referencePlan()
        let data = try JSONEncoder().encode(plan)
        let decoded = try JSONDecoder().decode(FlightPlan.self, from: data)
        #expect(decoded == plan)
    }
}

/// Smallest signed difference `a − b` for angles in degrees, wrapped to `-180...180`.
private func signedAngleDifference(_ a: Double, _ b: Double) -> Double {
    var difference = (a - b).truncatingRemainder(dividingBy: 360.0)
    if difference > 180.0 {
        difference -= 360.0
    } else if difference < -180.0 {
        difference += 360.0
    }
    return difference
}
