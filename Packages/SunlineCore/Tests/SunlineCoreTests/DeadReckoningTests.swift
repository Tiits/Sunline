import Foundation
import Testing

@testable import SunlineCore

/// Validation of dead reckoning (Part 2b): resolving coordinate-less fixes from the
/// printed leg track and distance.
///
/// The interpretation of the printed true track (initial vs mean bearing) and the
/// error-distribution choice are both *measured here*, not assumed — the numbers
/// behind ``DeadReckoner`` live in these tests. All bounds are set just above the
/// measured floor per the repo's test-tolerance rules.
@Suite("Dead reckoning")
struct DeadReckoningTests {

    // MARK: - Pipeline (reconcile the committed positioned text, build the plan)

    private static func fixtureURL(_ name: String, _ ext: String) -> URL {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: name, withExtension: ext)!
    }
    private static let reconciled: OFPReconciledDocument = {
        // swift-format-ignore
        let positioned = try! JSONDecoder().decode(
            PositionedDocument.self,
            from: try! Data(contentsOf: fixtureURL("lx19_ofp.postext", "json")))
        return try! OFPReconciler().reconcile(
            try! OFPParser.parse(positioned), resolver: BundledAirportTable())
    }()
    private static func builtPlan() throws -> FlightPlan {
        let takeoff = try #require(OFPFlightPlanBuilder.suggestedTakeoff(from: reconciled.header))
        return try OFPFlightPlanBuilder.flightPlan(from: reconciled, takeoff: takeoff, name: "LX19")
    }

    private static let geodesy = SphericalGeodesy()
    private static let nm = UnresolvedGap.metersPerNauticalMile

    private static func mean(_ xs: [Double]) -> Double { xs.reduce(0, +) / Double(xs.count) }

    // MARK: - Interpretation: the printed TT is the leg's initial bearing

    @Test("The printed true track is the leg's initial great-circle bearing, not the mean")
    func trackIsInitialBearing() throws {
        let plan = try Self.builtPlan()
        let wps = plan.waypoints
        var initErrors: [Double] = []
        var meanErrors: [Double] = []
        var gcClosures: [Double] = []
        print("[DeadReckoning] calibration legs (both endpoints resolved):")
        for k in 1..<wps.count {
            guard let a = wps[k - 1].coordinate, let b = wps[k].coordinate,
                let tt = wps[k].inboundTrackDegrees, let legM = wps[k].legDistanceInMeters
            else { continue }
            let initial = Self.geodesy.initialBearing(from: a, to: b)
            let midBearing = Self.geodesy.track(from: a, to: b, fraction: 0.5)
            let dInit = abs(signedDelta(tt - initial))
            let dMean = abs(signedDelta(tt - midBearing))
            let dr = Self.geodesy.destination(
                from: a, initialBearingDegrees: tt, distanceInMeters: legM)
            let closure = Self.geodesy.distance(from: dr, to: b) / Self.nm
            initErrors.append(dInit)
            meanErrors.append(dMean)
            gcClosures.append(closure)
            print(
                "  \(wps[k].identifier.padding(toLength: 8, withPad: " ", startingAt: 0))"
                    + "TT \(Int(tt))  init \(fmt(initial))  mean \(fmt(midBearing))  "
                    + "|TT-init| \(fmt(dInit))  |TT-mean| \(fmt(dMean))  DRgc \(fmt(closure)) nm")
        }
        print(
            "[DeadReckoning]   |TT-init| mean \(fmt(Self.mean(initErrors))) max \(fmt(initErrors.max()!)); "
                + "|TT-mean| mean \(fmt(Self.mean(meanErrors))) max \(fmt(meanErrors.max()!)); "
                + "DRgc closure mean \(fmt(Self.mean(gcClosures))) max \(fmt(gcClosures.max()!)) nm"
        )

        // Measured (sphere): |TT-init| mean 0.24 / max 0.51 deg — a single whole-degree
        // rounding. |TT-mean| mean ~1.9 / max ~4.3 deg. Bounds just above the floor.
        #expect(Self.mean(initErrors) < 0.30)
        #expect(initErrors.max()! < 0.55)
        // The mean bearing is decisively further from TT than the initial bearing is.
        #expect(Self.mean(meanErrors) > 1.5)
        #expect(Self.mean(meanErrors) > 4.0 * Self.mean(initErrors))
        // Initial-bearing dead reckoning closes tightly (measured max 3.6 nm on the
        // 376 nm leg — a fixed ±0.5° arm over a long arm).
        #expect(gcClosures.max()! < 4.0)
    }

    @Test("The TT-vs-initial residual is angular quantisation, flat with leg length")
    func residualIsAngularNotDistanceScaling() throws {
        let plan = try Self.builtPlan()
        let wps = plan.waypoints
        var lengths: [Double] = []
        var initErrors: [Double] = []
        var meanErrors: [Double] = []
        for k in 1..<wps.count {
            guard let a = wps[k - 1].coordinate, let b = wps[k].coordinate,
                let tt = wps[k].inboundTrackDegrees
            else { continue }
            lengths.append(Self.geodesy.distance(from: a, to: b) / Self.nm)
            initErrors.append(abs(signedDelta(tt - Self.geodesy.initialBearing(from: a, to: b))))
            meanErrors.append(
                abs(signedDelta(tt - Self.geodesy.track(from: a, to: b, fraction: 0.5))))
        }
        let cInit = correlation(lengths, initErrors)
        let cMean = correlation(lengths, meanErrors)
        print(
            "[DeadReckoning] corr(|TT-init|, dist) = \(fmt(cInit)); corr(|TT-mean|, dist) = \(fmt(cMean))"
        )
        // The initial-bearing residual does NOT grow with length (quantisation, not a
        // mis-identified mean); the mean-bearing residual strongly does.
        #expect(abs(cInit) < 0.4)
        #expect(cMean > 0.8)
    }

    // MARK: - destination round-trips (the DR primitive)

    @Test("destination inverts initialBearing/distance to a few metres")
    func destinationRoundTrips() throws {
        let plan = try Self.builtPlan()
        let wps = plan.waypoints
        var worst = 0.0
        for k in 1..<wps.count {
            guard let a = wps[k - 1].coordinate, let b = wps[k].coordinate else { continue }
            let back = Self.geodesy.destination(
                from: a, initialBearingDegrees: Self.geodesy.initialBearing(from: a, to: b),
                distanceInMeters: Self.geodesy.distance(from: a, to: b))
            worst = max(worst, Self.geodesy.distance(from: back, to: b))
        }
        print("[DeadReckoning] destination round-trip worst \(fmt(worst)) m")
        // Measured ~2.5 m (the geodetic-vs-geocentric frame), far below the 57 m sphere floor.
        #expect(worst < 5.0)
    }

    // MARK: - Gap closure per run + the gate + MANAG

    @Test("Dead reckoning closes every gap and reports the per-run closure error")
    func gapClosurePerRun() throws {
        let plan = try Self.builtPlan()
        let (dr, report) = try DeadReckoner().resolve(plan)
        for run in report.runs {
            let closure = run.rawClosureNauticalMiles.map { fmt($0) } ?? "open"
            print(
                "[DeadReckoning] \(run.fromIdentifier)->\(run.toIdentifier ?? "—") "
                    + "spans \(run.spannedIdentifiers) resolved \(run.resolvedIdentifiers.count) "
                    + "closure \(closure) nm sigma \(fmt(run.predictedSigmaNauticalMiles)) "
                    + "outcome \(run.outcome.rawValue)")
        }
        // Match by a distinctive spanned fix — identifiers like TOC/TOD repeat.
        func run(spanning fix: String) -> DeadReckoningRun {
            report.runs.first { $0.spannedIdentifiers.contains(fix) }!
        }

        // Departure + Europe: closed within budget, distributed. Measured closures
        // 1.2 / 3.1 nm — down from the 17.3 / 97.6 nm ellipse baseline.
        let departure = run(spanning: "MERIT")
        #expect(departure.fromIdentifier == "KEWR22R")
        #expect(departure.outcome == .distributed)
        #expect(departure.rawClosureNauticalMiles! < 1.6)
        let europe = run(spanning: "EVRIN")  // TOC#2 -> TOD#1 spans the 10 Europe fixes
        #expect(europe.outcome == .distributed)
        #expect(europe.rawClosureNauticalMiles! < 3.5)

        // Arrival: the curved BLM3G STAR blows the budget (measured ~8.6 nm, ~12x), so
        // it falls back to forward reckoning and flags low — condition 2 catching the
        // same thing the airway column does.
        let arrival = run(spanning: "PEVIT")
        #expect(arrival.toIdentifier == "LSZH14")
        #expect(arrival.outcome == .forwardOnlyOverBudget)
        #expect(arrival.rawClosureNauticalMiles! > 3.0 * arrival.predictedSigmaNauticalMiles)

        // MANAG shares TOD's printed minute, but the coincident-time spreader gives it
        // a distinct sub-minute instant before dead reckoning, so it now resolves
        // rather than being skipped: its short run closes and distributes, and its
        // former ~1 nm micro-gap closes.
        let manag = run(spanning: "MANAG")
        #expect(manag.outcome == .distributed)
        #expect(manag.resolvedIdentifiers == ["MANAG"])
        #expect(manag.unresolvedIdentifiers.isEmpty)

        // Every baseline gap now closes, including the last MANAG micro-gap.
        let gaps = dr.unresolvedGaps()
        print("[DeadReckoning] remaining gaps after DR: \(gaps.map { $0.id })")
        #expect(gaps.isEmpty)
        // No printed coordinate was overwritten: every originally-resolved waypoint is
        // unchanged and still .imported/.derived-as-before.
        for (before, after) in zip(plan.waypoints, dr.waypoints) where before.isResolved {
            #expect(before.coordinate == after.coordinate)
        }
    }

    // MARK: - Condition 1: leave-one-out, raw vs Bowditch

    @Test("Bowditch distribution improves individual derived positions, not just endpoints")
    func leaveOneOutRawVsBowditch() throws {
        let plan = try Self.builtPlan()
        let wps = plan.waypoints
        let raw = DeadReckoner(closureBudgetFactor: 0)  // factor 0 => never distribute
        let bow = DeadReckoner()  // default 3x => distribute within budget
        var rawErrors: [Double] = []
        var bowErrors: [Double] = []
        let interior = wps.indices.dropFirst().dropLast().filter { wps[$0].isResolved }
        for k in interior {
            let truth = wps[k].coordinate!
            // hide waypoint k, keep everything else
            var hidden = wps
            hidden[k].coordinate = nil
            let hiddenPlan = try FlightPlan(name: plan.name, anchor: plan.anchor, waypoints: hidden)
            func drError(_ reckoner: DeadReckoner) throws -> (error: Double, run: DeadReckoningRun)?
            {
                let (p, rep) = try reckoner.resolve(hiddenPlan)
                guard let c = p.waypoints[k].coordinate,
                    let run = rep.runs.first(where: {
                        $0.resolvedIdentifiers.contains(wps[k].identifier)
                    })
                else { return nil }
                return (Self.geodesy.distance(from: c, to: truth) / Self.nm, run)
            }
            // Only the fair test of distribution: waypoints whose run actually closed
            // and distributed (a forward-only or skipped run never distributes, so it
            // is not a distribution case).
            guard let r = try drError(raw), let b = try drError(bow),
                b.run.outcome == .distributed
            else { continue }
            print(
                "  LOO \(wps[k].identifier.padding(toLength: 8, withPad: " ", startingAt: 0)) "
                    + "raw \(fmt(r.error)) bow \(fmt(b.error))")
            rawErrors.append(r.error)
            bowErrors.append(b.error)
        }
        let rawMean = Self.mean(rawErrors)
        let bowMean = Self.mean(bowErrors)
        print(
            "[DeadReckoning] leave-one-out (n=\(rawErrors.count)): "
                + "RAW mean \(fmt(rawMean)) max \(fmt(rawErrors.max()!)); "
                + "BOWDITCH mean \(fmt(bowMean)) max \(fmt(bowErrors.max()!))")
        // Distribution improves BOTH mean and worst case — the accuracy claim, not just
        // the endpoint-closure it optimises by construction. Measured: mean 1.08->0.64,
        // max 3.43->0.95 nm.
        #expect(bowMean < rawMean)
        #expect(bowErrors.max()! < rawErrors.max()!)
        #expect(bowErrors.max()! < 1.05)  // measured 1.00; raw max 3.58
    }

    // MARK: - The headline: gaps drop out, events firm up, the sunrise is untouched

    /// The default-takeoff sunrise sits on the mid-Atlantic 5130N→EXIT1 leg, whose
    /// endpoints were already resolved, so dead reckoning cannot touch it. This is the
    /// exact string `OFPReconciliationTests` asserts off the pre-DR plan.
    private static let expectedSunrise =
        "SUNRISE 06:10:54Z ±29 s, 51.84N 25.19W, FL270, sun az 63.6, track 76.3, "
        + "relative 347.3, dh/dt 4.84e-03 deg/s, disc-crossing 109 s, "
        + "depression ±0.1248, floor 0.0160, gap 0.0000, total 0.1408"

    @Test("After dead reckoning the sunrise is byte-identical and the sunset firms up")
    func endToEndConsequences() throws {
        let base = try Self.builtPlan()
        let (dr, _) = try DeadReckoner().resolve(base)

        // 1. The default-takeoff sunrise is unchanged, byte for byte.
        let sunrise = try #require(SolarEventFinder().report(for: dr).events.first)
        #expect(sunrise.kind == .sunrise)
        #expect(sunrise.formattedLine == Self.expectedSunrise)

        // 2. The 14:04Z-takeoff sunset was 19:46:22Z ±370 s, UNRELIABLE, dominated by
        //    the Europe gap (gap 1.63°). After DR the gap term vanishes, so it becomes
        //    reliable and the uncertainty falls to the depression-model floor.
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let takeoff1404 = utc.date(
            from: DateComponents(year: 2026, month: 8, day: 18, hour: 14, minute: 4))!

        let before = try #require(
            SolarEventFinder().report(for: base.reAnchored(to: takeoff1404)).events.first)
        #expect(before.kind == .sunset)
        #expect(!before.isReliable)
        #expect(before.reliabilityCause == .unresolvedGap)
        #expect(before.uncertainty.positionGapDegrees > 1.0)

        let after = try #require(
            SolarEventFinder().report(for: dr.reAnchored(to: takeoff1404)).events.first)
        let seconds = try #require(after.worstCaseSeconds)
        print(
            "[DeadReckoning] 14:04Z sunset: before \(before.worstCaseSeconds.map { fmt($0) } ?? "-") s "
                + "(reliable=\(before.isReliable)) -> after \(fmt(seconds)) s "
                + "(reliable=\(after.isReliable), gap \(fmt(after.uncertainty.positionGapDegrees)))"
        )
        #expect(after.kind == .sunset)
        #expect(after.isReliable)
        #expect(after.unresolvedGapID == nil)
        #expect(after.uncertainty.positionGapDegrees == 0.0)
        #expect(seconds < 60)  // measured ~25 s, down from 370 s
        #expect(!after.positionGapIsMaterial)
    }

    // MARK: - Condition 3: procedure legs flagged low-confidence

    @Test("Procedure (SID/STAR) legs are detected and their waypoints flagged low-confidence")
    func procedureLegsFlagged() throws {
        // The detector itself.
        for procedure in ["EWR5", "BLM3G"] {
            #expect(OFPProcedureLeg.isProcedure(procedure))
        }
        for straight in ["DCT", "N217B", "UL612", "ETOPS", "NON-EXT", "TOC", "TOD", "TAXI", nil] {
            #expect(!OFPProcedureLeg.isProcedure(straight))
        }
        // MERIT is reached across the EWR5 SID, so even though the departure run
        // distributes, MERIT is low-confidence; the DCT fixes beside it are high.
        let plan = try Self.builtPlan()
        let (dr, _) = try DeadReckoner().resolve(plan)
        func wp(_ id: String) -> Waypoint { dr.waypoints.first { $0.identifier == id }! }
        #expect(wp("MERIT").inboundLegIsProcedure)
        #expect(wp("MERIT").derivedConfidence == .low)
        #expect(wp("HFD").derivedConfidence == .high)  // DCT, distributed
        // The whole arrival run fell back over budget, so its fixes are low too.
        #expect(wp("PEVIT").derivedConfidence == .low)
    }

    // MARK: - Condition 4: magnitude-gated gap warning

    @Test("A sub-material residual gap is not flagged as material")
    func residualGapNotMaterial() throws {
        // The real MANAG gap now closes (spread + dead-reckoned), so the magnitude
        // claim is exercised on a synthetic ~1 nm gap: one unresolved fix whose summed
        // leg distances (L) bow just past the direct chord (D). Such a gap, as an
        // elevation term at cruise, is dwarfed by the depression term and must never
        // dominate.
        func lvl(_ fl: Int) -> VerticalState { .level(fl) }
        // A ≈ 3 nm chord with a 3.6 nm routed path → maxDev = √(L²−D²)/2 ≈ 1 nm.
        let a = Coordinate(latitude: 50.0, longitude: 0.0)
        let b = Coordinate(latitude: 50.0, longitude: 0.05)  // ~1.93 nm east at this latitude
        let d = Self.geodesy.distance(from: a, to: b) / Self.nm
        let path = 2.8  // nm, summed leg distances across the gap → maxDev = √(L²−D²)/2 ≈ 1 nm
        let plan = try FlightPlan(
            name: "synthetic", anchor: Date(timeIntervalSince1970: 0),
            waypoints: [
                Waypoint(identifier: "A", coordinate: a, elapsed: 0, vertical: lvl(350)),
                Waypoint(
                    identifier: "M", elapsed: 60, vertical: lvl(350),
                    legDistanceInMeters: (path / 2) * Self.nm),
                Waypoint(
                    identifier: "B", coordinate: b, elapsed: 120, vertical: lvl(350),
                    legDistanceInMeters: (path - path / 2) * Self.nm),
            ])
        let gap = try #require(plan.unresolvedGaps().first)
        print(
            "[DeadReckoning] synthetic gap: L=\(fmt(path)) nm D=\(fmt(d)) nm "
                + "maxDev=\(fmt(gap.maxDeviationInNauticalMiles)) nm")
        #expect(gap.maxDeviationInNauticalMiles < 1.3)  // measured ~1.0 nm
        // ~1 nm / 60 = ~0.017 deg elevation, well under the ~0.12-0.15 deg depression.
        #expect(gap.maxDeviationInNauticalMiles / 60.0 < 0.05)
    }

    // MARK: - Shared-minute resolution, both orders

    private static func syntheticWaypoint(
        _ id: String, minute: Double, resolved: Bool, lon: Double, legNm: Double? = nil,
        trackDeg: Double? = nil
    ) -> Waypoint {
        Waypoint(
            identifier: id,
            coordinate: resolved ? Coordinate(latitude: 50, longitude: lon) : nil,
            elapsed: minute * 60.0, vertical: .level(350),
            legDistanceInMeters: legNm.map { $0 * nm }, inboundTrackDegrees: trackDeg)
    }

    /// The safety net, tested with spreading bypassed (a plan built directly). A
    /// to-be-reckoned fix that shares an instant with a *distinct-position* neighbour
    /// must be refused rather than placed — in **both** orders. Order 1 (resolved
    /// then unresolved) is the preceding check; order 2 (unresolved then resolved) is
    /// the following-anchor check the old preceding-only skip was blind to, and the
    /// direction that broke LX39/LX41.
    @Test("Dead reckoning refuses a zero-duration placement in both tie orders")
    func directionalSkipBothOrders() throws {
        // Order 1: P (resolved) then Q (unresolved) share minute 2.
        let order1 = try FlightPlan(
            name: "order1", anchor: Date(timeIntervalSince1970: 0),
            waypoints: [
                Self.syntheticWaypoint("A", minute: 0, resolved: true, lon: 0),
                Self.syntheticWaypoint("P", minute: 2, resolved: true, lon: 1, legNm: 8),
                Self.syntheticWaypoint(
                    "Q", minute: 2, resolved: false, lon: 0, legNm: 2, trackDeg: 90),
                Self.syntheticWaypoint("B", minute: 4, resolved: true, lon: 2, legNm: 8),
            ])
        let (dr1, _) = try DeadReckoner().resolve(order1)  // must not throw
        #expect(!dr1.waypoints.first { $0.identifier == "Q" }!.isResolved)

        // Order 2: U (unresolved) then V (resolved) share minute 2 — the LX39/LX41 case.
        let order2 = try FlightPlan(
            name: "order2", anchor: Date(timeIntervalSince1970: 0),
            waypoints: [
                Self.syntheticWaypoint("A", minute: 0, resolved: true, lon: 0),
                Self.syntheticWaypoint(
                    "U", minute: 2, resolved: false, lon: 0, legNm: 2, trackDeg: 90),
                Self.syntheticWaypoint("V", minute: 2, resolved: true, lon: 1, legNm: 8),
                Self.syntheticWaypoint("B", minute: 4, resolved: true, lon: 2, legNm: 8),
            ])
        let (dr2, _) = try DeadReckoner().resolve(order2)  // must not throw (the bug)
        #expect(!dr2.waypoints.first { $0.identifier == "U" }!.isResolved)
    }

    /// The normal path: with spreading applied first (as the OFP builder does), the
    /// shared minute becomes distinct, so the formerly-tied unresolved fix now
    /// dead-reckons cleanly — again in both orders.
    @Test("Spread-then-reckon resolves the tied fix without a zero-duration leg, both orders")
    func spreadThenReckonBothOrders() throws {
        func pipeline(unresolvedFirst: Bool) throws -> FlightPlan {
            let raw = [
                Self.syntheticWaypoint("A", minute: 0, resolved: true, lon: 0),
                Self.syntheticWaypoint(
                    "PREV", minute: 1, resolved: true, lon: 1, legNm: 20, trackDeg: 90),
                Self.syntheticWaypoint(
                    "X", minute: 2, resolved: !unresolvedFirst, lon: 2, legNm: 6, trackDeg: 90),
                Self.syntheticWaypoint(
                    "Y", minute: 2, resolved: unresolvedFirst, lon: 3, legNm: 2, trackDeg: 90),
                Self.syntheticWaypoint(
                    "NEXT", minute: 3, resolved: true, lon: 4, legNm: 6, trackDeg: 90),
                Self.syntheticWaypoint(
                    "B", minute: 4, resolved: true, lon: 5, legNm: 20, trackDeg: 90),
            ]
            let (spread, _) = try CoincidentTimeSpreader.spread(raw)
            let plan = try FlightPlan(
                name: "p", anchor: Date(timeIntervalSince1970: 0), waypoints: spread)
            let (dr, _) = try DeadReckoner().resolve(plan)  // must not throw
            return dr
        }
        for unresolvedFirst in [true, false] {
            let dr = try pipeline(unresolvedFirst: unresolvedFirst)
            let x = dr.waypoints.first { $0.identifier == "X" }!
            let y = dr.waypoints.first { $0.identifier == "Y" }!
            // Both members carry a coordinate now, at distinct instants.
            #expect(x.isResolved && y.isResolved)
            #expect(x.elapsed < y.elapsed)
        }
    }

    // MARK: - Helpers

    private func fmt(_ x: Double) -> String { String(format: "%.2f", x) }
}

/// Signed smallest angle `a` reduced to `(-180, 180]`.
private func signedDelta(_ a: Double) -> Double {
    var d = a.truncatingRemainder(dividingBy: 360)
    if d > 180 { d -= 360 }
    if d <= -180 { d += 360 }
    return d
}

private func correlation(_ xs: [Double], _ ys: [Double]) -> Double {
    let n = Double(xs.count)
    let mx = xs.reduce(0, +) / n
    let my = ys.reduce(0, +) / n
    let cov = zip(xs, ys).reduce(0) { $0 + ($1.0 - mx) * ($1.1 - my) }
    let sx = xs.reduce(0) { $0 + ($1 - mx) * ($1 - mx) }.squareRoot()
    let sy = ys.reduce(0) { $0 + ($1 - my) * ($1 - my) }.squareRoot()
    return (sx > 0 && sy > 0) ? cov / (sx * sy) : 0
}
