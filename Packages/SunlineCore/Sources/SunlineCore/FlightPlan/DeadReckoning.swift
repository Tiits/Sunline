import Foundation

/// Resolves coordinate-less waypoints by **dead reckoning** forward from the nearest
/// preceding resolved point, using the OFP's printed leg track and distance.
///
/// ## What the OFP's printed track is — measured, not assumed
///
/// The OFP prints `MT (TT)` per leg. Measured across the nine LX19 legs whose
/// endpoints are both resolved (so the true bearing is computable):
///
/// - `|TT − initial great-circle bearing|` averaged **0.24°**, peaked **0.51°** — a
///   single whole-degree rounding (uniform ±0.5°, σ ≈ 0.29°), flat with leg length
///   (corr with distance ≈ 0). So the OFP prints **`round(true initial track)`**
///   directly; the earlier "magnetic minus rounded variation" hypothesis is *not*
///   what the data shows — a two-step subtraction would leave a compounded spread
///   wider than ±0.5°, which is absent.
/// - `|TT − mean bearing|` averaged 1.92° and *grew* with leg length (corr ≈ +0.94).
///
/// So TT is the leg's great-circle **initial** azimuth. Dead reckoning therefore
/// uses ``Geodesy/destination(from:initialBearingDegrees:distanceInMeters:)`` with
/// the printed track as the initial bearing. (Treating TT as a constant heading /
/// mean bearing instead gave 8× the closure error: mean 9.0 nm vs 1.1 nm.)
///
/// ## Closure, distribution, and its gate
///
/// Where an unresolved run sits between two resolved anchors, forward reckoning to
/// the *known* far anchor yields a **closure error** — a free accuracy check. That
/// misclosure is distributed back across the run by the **compass (Bowditch) rule**,
/// proportional to cumulative distance, so the run starts and ends exactly on its
/// anchors. Measured leave-one-out (hide a printed fix, reckon it): distribution
/// improved individual positions, not just the endpoints — mean 1.08 → 0.64 nm, max
/// 3.43 → 0.95 nm — so it is an accuracy gain, not merely a cosmetic de-kinking.
///
/// Distribution is **gated** (``closureBudgetFactor``): the closure expected from
/// pure rounding is a random walk of per-leg lateral error (σ ≈ 0.29° × leg) and
/// along-track error (σ ≈ 0.29 nm). When the measured closure exceeds that budget by
/// more than the factor, the error did **not** accumulate gradually — a curved
/// procedure leg or a bad datum — and smearing it would corrupt otherwise-good
/// waypoints, so the run falls back to pure forward reckoning and is flagged
/// ``DerivedConfidence/low``. On LX19 only the arrival trips it (12× over budget:
/// the curved BLM3G STAR), independently confirming what the airway column already
/// says (see `OFPProcedureLeg`).
///
/// ## What is never done
///
/// - A printed coordinate is never overwritten; only coordinate-less waypoints are
///   filled, with provenance ``Provenance/derived`` so a later OFP release merges
///   rather than clobbers them.
/// - A leg's track or distance is never invented: if either is missing the waypoint
///   stays unresolved.
/// - A waypoint is never placed if doing so would create a **zero-duration** leg —
///   two distinct positions at one instant, which ``FlightPlan`` rejects. The OFP
///   quantises times to the whole minute, so a sub-minute leg (LX19's `TOD → MANAG`,
///   LX39's `GTQ → TOD`, LX41's `POGZI → ETP9`) prints the same TTM on both ends.
///   That sub-minute timing is normally recovered *before* dead reckoning by
///   ``CoincidentTimeSpreader``, so both ends carry distinct instants by the time we
///   resolve them. The zero-duration guard here is the fallback for the runs the
///   spreader could not recover — a tie at the very first/last minute, or a zero-DIST
///   leg — and it checks **both** the preceding placed point and the following exit
///   anchor (the direction a preceding-only check is blind to). On such a run the
///   spanned waypoint stays unresolved and its gap remains, surfaced, not hidden
///   (see [[surface-uncertainty-no-silent-drops]]).
public struct DeadReckoner: Sendable {

    /// Multiple of the rounding-error budget beyond which a run's closure is treated
    /// as *not* gradual accumulation, so distribution is suppressed and the run is
    /// flagged low-confidence. 3.0 is derived, not round: under the random-walk
    /// rounding model a closure exceeding 3× the expected RMS is a ~10⁻⁴ event, so it
    /// is strong evidence the model (straight legs, whole-degree rounding) is
    /// violated. On LX19 the legitimate runs measure ≤1.6× budget and the STAR-fouled
    /// arrival measures 12×, so 3.0 sits in a wide empty band between them.
    public var closureBudgetFactor: Double

    public init(closureBudgetFactor: Double = 3.0) {
        self.closureBudgetFactor = closureBudgetFactor
    }

    // Per-leg rounding-error standard deviations, the basis of the closure budget.
    // Track is printed to a whole degree → uniform on ±0.5° → σ = 1/√12 deg. Distance
    // is printed to a whole nautical mile → uniform on ±0.5 nm → σ = 1/√12 nm.
    private static let trackSigmaRadiansPerNauticalMile =
        (1.0 / 12.0.squareRoot()) * .pi / 180.0
    private static let alongTrackSigmaMeters =
        (1.0 / 12.0.squareRoot()) * UnresolvedGap.metersPerNauticalMile
    private static let metersPerNauticalMile = UnresolvedGap.metersPerNauticalMile

    /// Resolve `plan`'s coordinate-less waypoints, returning the resolved plan and a
    /// per-run ``DeadReckoningReport``.
    ///
    /// - Throws: any ``FlightPlanError`` the resolved waypoints would violate (they
    ///   should not: resolved coordinates are untouched and zero-duration placements
    ///   are refused above).
    public func resolve(_ plan: FlightPlan) throws
        -> (plan: FlightPlan, report: DeadReckoningReport)
    {
        try resolve(plan, using: SphericalGeodesy())
    }

    /// ``resolve(_:)`` with an explicit geodesy.
    public func resolve(_ plan: FlightPlan, using geodesy: some Geodesy) throws
        -> (plan: FlightPlan, report: DeadReckoningReport)
    {
        var waypoints = plan.waypoints
        var runs: [DeadReckoningRun] = []

        // Each maximal span of unresolved waypoints bounded by a preceding resolved
        // anchor. Terminals are always resolved, so every run also has a following
        // resolved anchor (a truly open trailing run is handled defensively).
        var index = 0
        while index < waypoints.count {
            guard waypoints[index].isResolved else {
                index += 1
                continue
            }
            // A run starts if the next waypoint is unresolved.
            guard index + 1 < waypoints.count, !waypoints[index + 1].isResolved else {
                index += 1
                continue
            }
            let entry = index
            var cursor = index + 1
            while cursor < waypoints.count, !waypoints[cursor].isResolved { cursor += 1 }
            let exit = cursor < waypoints.count ? cursor : nil  // nil == open (no closing anchor)

            let run = resolveRun(&waypoints, entry: entry, exit: exit, using: geodesy)
            runs.append(run)
            index = cursor
        }

        let resolved = try FlightPlan(name: plan.name, anchor: plan.anchor, waypoints: waypoints)
        return (resolved, DeadReckoningReport(runs: runs))
    }

    // MARK: - One run

    private func resolveRun(
        _ waypoints: inout [Waypoint], entry: Int, exit: Int?, using geodesy: some Geodesy
    ) -> DeadReckoningRun {
        let spannedEnd = (exit ?? waypoints.count) - 1
        let spannedIdentifiers = (entry + 1...spannedEnd).map { waypoints[$0].identifier }

        // Forward-chain from the entry anchor. `placed` collects the reckoned points
        // (index, raw coordinate, cumulative distance) up to the first stop, if any.
        var placed: [(index: Int, coordinate: Coordinate, cumulativeMeters: Double)] = []
        var position = waypoints[entry].coordinate!
        var previousElapsed = waypoints[entry].elapsed
        var cumulative = 0.0
        var stopped = false
        var pathLengthMeters = 0.0
        var varianceMeters2 = 0.0

        for k in (entry + 1)...spannedEnd {
            guard let track = waypoints[k].inboundTrackDegrees,
                let legMeters = waypoints[k].legDistanceInMeters
            else {
                stopped = true
                break
            }  // never invent a track/distance
            // Never create a zero-duration leg: refuse to place a waypoint that shares
            // an instant with a distinct-position neighbour, and stop the chain. Both
            // directions must be checked — the preceding placed point (`previousElapsed`)
            // and the following resolved *exit* anchor. The upstream
            // ``CoincidentTimeSpreader`` normally makes the shared minute distinct before
            // we get here, so this is the fallback for the runs it could not recover (a
            // tie at the very first/last minute, or a zero-DIST leg); on those it leaves
            // the gap rather than fabricating an infinite-speed leg.
            if waypoints[k].elapsed == previousElapsed {
                stopped = true
                break
            }
            if let exit, waypoints[k].elapsed == waypoints[exit].elapsed {
                stopped = true
                break
            }

            position = geodesy.destination(
                from: position, initialBearingDegrees: track, distanceInMeters: legMeters)
            cumulative += legMeters
            pathLengthMeters += legMeters
            varianceMeters2 += Self.legVarianceMeters2(legMeters: legMeters)
            placed.append((k, position, cumulative))
            previousElapsed = waypoints[k].elapsed
        }

        // Closure: only when the chain reached a resolved exit anchor without stopping.
        var closureMeters: Double?
        if let exit, !stopped, let last = placed.last {
            guard let track = waypoints[exit].inboundTrackDegrees,
                let legMeters = waypoints[exit].legDistanceInMeters
            else {
                return finishOpen(
                    &waypoints, entry: entry, exit: exit, placed: placed,
                    spanned: spannedIdentifiers, pathLengthMeters: pathLengthMeters)
            }
            let drExit = geodesy.destination(
                from: last.coordinate, initialBearingDegrees: track, distanceInMeters: legMeters)
            pathLengthMeters += legMeters
            varianceMeters2 += Self.legVarianceMeters2(legMeters: legMeters)
            closureMeters = geodesy.distance(from: drExit, to: waypoints[exit].coordinate!)

            let sigmaMeters = varianceMeters2.squareRoot()
            let withinBudget = closureMeters! <= closureBudgetFactor * sigmaMeters
            let outcome: DeadReckoningOutcome = withinBudget ? .distributed : .forwardOnlyOverBudget

            if withinBudget {
                // The compass-rule denominator is the FULL path to the exit anchor
                // (spanned legs + the closing leg), so a fix one hop short of the exit
                // takes almost all the closure and one just past the entry takes almost
                // none. Using only the spanned length would hand the last spanned fix
                // the entire misclosure.
                distribute(
                    &waypoints, placed: placed, drExit: drExit,
                    realExit: waypoints[exit].coordinate!, totalMeters: cumulative + legMeters,
                    using: geodesy)
            } else {
                assign(&waypoints, placed: placed, forceLow: true)
            }
            return DeadReckoningRun(
                fromID: waypoints[entry].id, toID: waypoints[exit].id,
                fromIdentifier: waypoints[entry].identifier,
                toIdentifier: waypoints[exit].identifier,
                spannedIdentifiers: spannedIdentifiers,
                resolvedIdentifiers: placed.map { waypoints[$0.index].identifier },
                unresolvedIdentifiers: spannedIdentifiers.filter { ident in
                    !placed.contains { waypoints[$0.index].identifier == ident }
                },
                pathLengthNauticalMiles: pathLengthMeters / Self.metersPerNauticalMile,
                rawClosureNauticalMiles: closureMeters! / Self.metersPerNauticalMile,
                predictedSigmaNauticalMiles: sigmaMeters / Self.metersPerNauticalMile,
                outcome: outcome)
        }

        // No closing anchor reached (open run, missing data, or a zero-duration stop):
        // keep the forward reckoning, flagged low; leave the rest unresolved.
        return finishOpen(
            &waypoints, entry: entry, exit: exit, placed: placed,
            spanned: spannedIdentifiers, pathLengthMeters: pathLengthMeters)
    }

    private func finishOpen(
        _ waypoints: inout [Waypoint], entry: Int, exit: Int?,
        placed: [(index: Int, coordinate: Coordinate, cumulativeMeters: Double)],
        spanned: [String], pathLengthMeters: Double
    ) -> DeadReckoningRun {
        assign(&waypoints, placed: placed, forceLow: true)
        let outcome: DeadReckoningOutcome = placed.isEmpty ? .skipped : .forwardOnlyOpen
        let resolvedIdents = placed.map { waypoints[$0.index].identifier }
        return DeadReckoningRun(
            fromID: waypoints[entry].id,
            toID: exit.map { waypoints[$0].id },
            fromIdentifier: waypoints[entry].identifier,
            toIdentifier: exit.map { waypoints[$0].identifier },
            spannedIdentifiers: spanned,
            resolvedIdentifiers: resolvedIdents,
            unresolvedIdentifiers: spanned.filter { !resolvedIdents.contains($0) },
            pathLengthNauticalMiles: pathLengthMeters / Self.metersPerNauticalMile,
            rawClosureNauticalMiles: nil,
            predictedSigmaNauticalMiles: 0.0,
            outcome: outcome)
    }

    // MARK: - Placement

    /// Compass-rule distribution: shift each placed point along the closure bearing by
    /// a fraction of the misclosure proportional to its cumulative distance, so the
    /// run ends exactly on the known anchor. Confidence is `.low` only for points
    /// reached across a procedure leg; the rest are `.high`.
    private func distribute(
        _ waypoints: inout [Waypoint],
        placed: [(index: Int, coordinate: Coordinate, cumulativeMeters: Double)],
        drExit: Coordinate, realExit: Coordinate, totalMeters: Double, using geodesy: some Geodesy
    ) {
        let closureBearing = geodesy.initialBearing(from: drExit, to: realExit)
        let closureMeters = geodesy.distance(from: drExit, to: realExit)
        for point in placed {
            let fraction = totalMeters > 0 ? point.cumulativeMeters / totalMeters : 0.0
            let adjusted = geodesy.destination(
                from: point.coordinate, initialBearingDegrees: closureBearing,
                distanceInMeters: fraction * closureMeters)
            set(&waypoints[point.index], coordinate: adjusted, forceLow: false)
        }
    }

    /// Assign the raw forward-reckoned coordinates without distribution.
    private func assign(
        _ waypoints: inout [Waypoint],
        placed: [(index: Int, coordinate: Coordinate, cumulativeMeters: Double)],
        forceLow: Bool
    ) {
        for point in placed {
            set(&waypoints[point.index], coordinate: point.coordinate, forceLow: forceLow)
        }
    }

    /// Fill one waypoint's coordinate as `.derived`, choosing its confidence: `.low`
    /// when the run forced it (over budget / open) or its inbound leg is a procedure.
    private func set(_ waypoint: inout Waypoint, coordinate: Coordinate, forceLow: Bool) {
        waypoint.coordinate = coordinate
        waypoint.provenance.coordinate = .derived
        waypoint.derivedConfidence =
            (forceLow || waypoint.inboundLegIsProcedure) ? .low : .high
    }

    /// Variance (m²) one leg contributes to the closure budget: lateral from track
    /// rounding (σ = legMeters · σ_track) plus along-track from distance rounding.
    private static func legVarianceMeters2(legMeters: Double) -> Double {
        let lateralMeters = legMeters * trackSigmaRadiansPerNauticalMile
        return lateralMeters * lateralMeters + alongTrackSigmaMeters * alongTrackSigmaMeters
    }
}

/// What dead reckoning did with one unresolved run.
public enum DeadReckoningOutcome: String, Sendable, Hashable, Codable {
    /// Closed onto the far anchor within the error budget; misclosure distributed.
    case distributed
    /// Closed, but the closure exceeded the budget (a curved leg or bad datum), so the
    /// run was placed by pure forward reckoning and flagged ``DerivedConfidence/low``.
    case forwardOnlyOverBudget
    /// No closing anchor was reached (a genuinely open trailing run); forward-reckoned
    /// and flagged low-confidence.
    case forwardOnlyOpen
    /// Nothing was reckoned — every spanned waypoint was refused (zero-duration or
    /// missing track/distance). The run's gap remains.
    case skipped
}

/// The dead-reckoning result for one unresolved run: its anchors, which spanned
/// waypoints were resolved versus left unresolved, the free closure measurement, and
/// the outcome. The single source of truth a test or the UI reads for per-gap
/// accuracy.
public struct DeadReckoningRun: Sendable, Hashable, Codable {
    public let fromID: String
    public let toID: String?
    public let fromIdentifier: String
    public let toIdentifier: String?
    /// Every coordinate-less waypoint in the run, in order.
    public let spannedIdentifiers: [String]
    /// Those this pass dead-reckoned (a coordinate was filled).
    public let resolvedIdentifiers: [String]
    /// Those left unresolved (zero-duration or missing track/distance).
    public let unresolvedIdentifiers: [String]
    /// Summed leg distances across the run, in nautical miles.
    public let pathLengthNauticalMiles: Double
    /// Closure error against the known far anchor, in nautical miles — the free
    /// accuracy check. `nil` for an open run with no closing anchor.
    public let rawClosureNauticalMiles: Double?
    /// The closure expected from pure whole-unit rounding (random walk), in nautical
    /// miles. The budget the gate compares ``rawClosureNauticalMiles`` against.
    public let predictedSigmaNauticalMiles: Double
    public let outcome: DeadReckoningOutcome
}

/// The whole-plan dead-reckoning report: one entry per unresolved run.
public struct DeadReckoningReport: Sendable, Hashable, Codable {
    public let runs: [DeadReckoningRun]

    public init(runs: [DeadReckoningRun]) { self.runs = runs }

    /// Total spanned waypoints this pass resolved.
    public var resolvedCount: Int { runs.reduce(0) { $0 + $1.resolvedIdentifiers.count } }
}
