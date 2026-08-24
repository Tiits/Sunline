import Foundation
import Testing

@testable import SunlineCore

/// Validation of ``CoincidentTimeSpreader`` — recovering sub-minute timing for the
/// waypoints the OFP quantised onto the same whole minute.
///
/// The asymmetry that caused the LX39/LX41 failures is the theme: whether the
/// resolved or the unresolved member of a tied pair comes first is irrelevant to
/// spreading (it works purely on elapsed time and leg distance), and both orders
/// are exercised here.
@Suite("Coincident-time spreader")
struct CoincidentTimeSpreaderTests {

    private static let nm = UnresolvedGap.metersPerNauticalMile
    private static func fmt(_ x: Double) -> String { String(format: "%.3f", x) }

    /// One waypoint at `minute` (whole minutes → seconds), optionally resolved,
    /// carrying `legNm` as its inbound leg distance.
    private static func wp(
        _ id: String, minute: Double, resolved: Bool = false, legNm: Double? = nil
    ) -> Waypoint {
        Waypoint(
            identifier: id,
            coordinate: resolved ? Coordinate(latitude: 50, longitude: 0) : nil,
            elapsed: minute * 60.0,
            vertical: .level(350),
            legDistanceInMeters: legNm.map { $0 * nm })
    }

    // MARK: - Both orders spread identically (resolution is irrelevant)

    @Test("A tied pair spreads the same whether the resolved or unresolved fix is first")
    func bothOrdersSpreadIdentically() throws {
        // prev@1 min, tie{X,Y}@2 min, next@3 min. Symmetric leg distances so the two
        // orders differ only in which member carries a coordinate.
        func run(unresolvedFirst: Bool) -> [Waypoint] {
            [
                Self.wp("PREV", minute: 1, resolved: true, legNm: 20),
                Self.wp("X", minute: 2, resolved: !unresolvedFirst, legNm: 6),
                Self.wp("Y", minute: 2, resolved: unresolvedFirst, legNm: 2),
                Self.wp("NEXT", minute: 3, resolved: true, legNm: 6),
            ]
        }
        let (aWps, aAdj) = try CoincidentTimeSpreader.spread(run(unresolvedFirst: false))
        let (bWps, bAdj) = try CoincidentTimeSpreader.spread(run(unresolvedFirst: true))

        // Same times regardless of which member is resolved.
        #expect(aWps.map(\.elapsed) == bWps.map(\.elapsed))
        for adj in [aAdj, bAdj] {
            #expect(adj.count == 1)
            guard case .spread(let maxShift) = adj[0].outcome else {
                Issue.record("expected .spread, got \(adj[0].outcome)")
                return
            }
            #expect(maxShift < CoincidentTimeSpreader.roundingWindowSeconds)
        }

        let x = aWps[1].elapsed
        let y = aWps[2].elapsed
        let e = 120.0
        print("[Spreader] both-orders: X=\(Self.fmt(x)) Y=\(Self.fmt(y)) (E=120)")
        // Distinct, ordered, strictly inside the ±30 s window, centred on E.
        #expect(x < y)
        #expect(abs(x - e) < 30 && abs(y - e) < 30)
        #expect(abs((e - x) - (y - e)) < 1e-9)  // symmetric about E
        // Only the tied members are marked derived; the anchors stay imported.
        #expect(aWps[1].provenance.elapsed == .derived)
        #expect(aWps[2].provenance.elapsed == .derived)
        #expect(aWps[0].provenance.elapsed == .imported)
        #expect(aWps[3].provenance.elapsed == .imported)
    }

    // MARK: - Three-member run, spaced by cumulative distance

    @Test("A three-way tie is centred on E and spaced in proportion to cumulative distance")
    func threeMemberRunProportional() throws {
        // legs: prev→X 4, X→Y 1, Y→Z 3, Z→next 4 (nm); bracket 12 nm over 120 s.
        let input = [
            Self.wp("PREV", minute: 1, resolved: true, legNm: 4),
            Self.wp("X", minute: 2, legNm: 4),
            Self.wp("Y", minute: 2, legNm: 1),
            Self.wp("Z", minute: 2, legNm: 3),
            Self.wp("NEXT", minute: 3, resolved: true, legNm: 4),
        ]
        let (wps, adj) = try CoincidentTimeSpreader.spread(input)
        let (x, y, z) = (wps[1].elapsed, wps[2].elapsed, wps[3].elapsed)
        print("[Spreader] 3-member: X=\(Self.fmt(x)) Y=\(Self.fmt(y)) Z=\(Self.fmt(z))")

        #expect(adj.count == 1)
        // Strictly increasing, all inside the window, extremes symmetric about E=120.
        #expect(x < y && y < z)
        for t in [x, y, z] { #expect(abs(t - 120) < 30) }
        #expect(abs((120 - x) - (z - 120)) < 1e-9)
        // Spacing proportional to leg distance: X→Y is 1 nm, Y→Z is 3 nm, so the time
        // gaps are in a 1:3 ratio.
        #expect(abs((z - y) - 3 * (y - x)) < 1e-6)
    }

    // MARK: - The invariant holds on a real-shaped run

    @Test("Every adjusted time lands strictly within its printed rounding window")
    func adjustedTimesWithinWindow() throws {
        // LX39-shaped: SUTAL@9:59, {GTQ,TOD}@10:03, BAMEV@10:12. GTQ 31 nm, TOD 2 nm,
        // BAMEV 72 nm.
        let input = [
            Self.wp("SUTAL", minute: 599, resolved: true, legNm: 85),
            Self.wp("GTQ", minute: 603, legNm: 31),
            Self.wp("TOD", minute: 603, resolved: true, legNm: 2),
            Self.wp("BAMEV", minute: 612, legNm: 72),
            Self.wp("END", minute: 620, resolved: true, legNm: 60),
        ]
        let printed = input.map(\.elapsed)
        let (wps, _) = try CoincidentTimeSpreader.spread(input)
        for k in wps.indices where wps[k].elapsed != printed[k] {
            #expect(abs(wps[k].elapsed - printed[k]) < CoincidentTimeSpreader.roundingWindowSeconds)
        }
        // Monotone non-decreasing overall (what FlightPlan then validates).
        for k in 1..<wps.count { #expect(wps[k].elapsed >= wps[k - 1].elapsed) }
    }

    // MARK: - Fallbacks: left untouched, reported, never clamped

    @Test("A tie at the very first or last minute is left for the fallback")
    func unbracketedTieLeftAlone() throws {
        // Tie at the start (no earlier anchor).
        let atStart = [
            Self.wp("A", minute: 0, resolved: true, legNm: nil),
            Self.wp("B", minute: 0, resolved: true, legNm: 1),
            Self.wp("C", minute: 5, resolved: true, legNm: 40),
        ]
        let (sWps, sAdj) = try CoincidentTimeSpreader.spread(atStart)
        #expect(sWps.map(\.elapsed) == atStart.map(\.elapsed))  // untouched
        #expect(sAdj.count == 1 && sAdj[0].outcome == .leftUnbracketed)

        // Tie at the end (no later anchor).
        let atEnd = [
            Self.wp("A", minute: 0, resolved: true, legNm: nil),
            Self.wp("B", minute: 5, resolved: true, legNm: 40),
            Self.wp("C", minute: 5, resolved: true, legNm: 1),
        ]
        let (eWps, eAdj) = try CoincidentTimeSpreader.spread(atEnd)
        #expect(eWps.map(\.elapsed) == atEnd.map(\.elapsed))
        #expect(eAdj.count == 1 && eAdj[0].outcome == .leftUnbracketed)
    }

    @Test("A missing DIST on a bracket leg leaves the run for the fallback")
    func zeroOrMissingDistLeftAlone() throws {
        let input = [
            Self.wp("PREV", minute: 1, resolved: true, legNm: 6),
            Self.wp("X", minute: 2, legNm: nil),  // no DIST → underivable spacing
            Self.wp("Y", minute: 2, resolved: true, legNm: 2),
            Self.wp("NEXT", minute: 3, resolved: true, legNm: 6),
        ]
        let (wps, adj) = try CoincidentTimeSpreader.spread(input)
        #expect(wps.map(\.elapsed) == input.map(\.elapsed))
        #expect(adj.count == 1 && adj[0].outcome == .leftUnbracketed)
        #expect(wps.allSatisfy { $0.provenance.elapsed == .imported })
    }

    @Test("A spread too wide to fit the window is reported inconsistent, not clamped")
    func inconsistentRunLeftAlone() throws {
        // X and Y are 10 nm apart but the flanking bracket spans only 120 s — they
        // could not genuinely share a minute. requiredSeconds ≥ 30 → left untouched.
        let input = [
            Self.wp("PREV", minute: 1, resolved: true, legNm: 0.1),
            Self.wp("X", minute: 2, legNm: 0.1),
            Self.wp("Y", minute: 2, resolved: true, legNm: 10),
            Self.wp("NEXT", minute: 3, resolved: true, legNm: 0.1),
        ]
        let (wps, adj) = try CoincidentTimeSpreader.spread(input)
        #expect(wps.map(\.elapsed) == input.map(\.elapsed))  // not clamped
        #expect(adj.count == 1)
        guard case .leftInconsistent(let required) = adj[0].outcome else {
            Issue.record("expected .leftInconsistent, got \(adj[0].outcome)")
            return
        }
        print("[Spreader] inconsistent required=\(Self.fmt(required)) s")
        #expect(required >= CoincidentTimeSpreader.roundingWindowSeconds)
    }

    @Test("A plan with no shared minutes is returned unchanged")
    func noTiesUnchanged() throws {
        let input = [
            Self.wp("A", minute: 0, resolved: true),
            Self.wp("B", minute: 1, resolved: true, legNm: 8),
            Self.wp("C", minute: 2, resolved: true, legNm: 8),
        ]
        let (wps, adj) = try CoincidentTimeSpreader.spread(input)
        #expect(wps == input)
        #expect(adj.isEmpty)
    }
}
