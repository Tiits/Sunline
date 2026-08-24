import Foundation

/// Recovers **sub-minute timing** for waypoints the OFP quantised onto the same
/// whole minute, so two distinct positions no longer share one instant.
///
/// ## Why this exists
///
/// The OFP prints each waypoint's elapsed time (TTM) rounded to the whole minute.
/// A leg flown in well under a minute therefore prints the *same* TTM on both ends
/// (LX19's `TOD → MANAG`, LX39's `GTQ → TOD`, LX41's `POGZI → ETP9` — each ≤2 nm
/// apart). Once both ends carry a coordinate — either printed, or filled by
/// ``DeadReckoner`` — a shared instant is a zero-duration leg implying infinite
/// ground speed, which ``FlightPlan`` rightly rejects
/// (``FlightPlanError/zeroDurationBetweenDistinctCoordinates(atIndex:)``).
///
/// The document already carries what's needed to undo the rounding: it prints DIST
/// for every leg, and IAS/MACH for the surrounding ones, so the true offset within
/// a shared minute is *derivable* rather than invented. We spread the tied members
/// across the minute in proportion to cumulative leg distance, at the local ground
/// speed implied by the flanking legs.
///
/// ## The invariant — and why it is the point, not a detail
///
/// **No printed time may move outside its own rounding window.** A printed
/// whole-minute TTM is evidence that the true time lies within ±30 s of it, and
/// that constraint holds for *every* waypoint, tied ones included. The tempting
/// shortcut — interpolate each tied point's time by cumulative-distance fraction
/// between the two flanking *distinct*-time anchors — discards that evidence: on
/// LX19 it would place `TOD` ~40 s past its printed minute, because it trusts a
/// constant-ground-speed assumption across a 53 nm bracket *spanning a descent*
/// over `TOD`'s own printed minute — much weaker evidence about `TOD` than the
/// minute the OFP actually printed for it. So instead each tied run is placed
/// **centred on its printed value** with distance-proportional spacing, and every
/// member is guaranteed to stay strictly inside ±30 s of what was printed.
///
/// Two consequences of the ±30 s bound, both relied on here:
///
/// - **Monotonicity for free.** Any waypoint with a *distinct* printed minute is at
///   least 60 s away and is never moved, so a member confined to a strict ±30 s
///   window can never cross it. The bound is strict (`< 30`, not `≤`) precisely so
///   the edges of two adjacent shared minutes cannot touch.
/// - **No new uncertainty.** The introduced shift is bounded by the ±30 s
///   quantisation already present, so this adds nothing that wasn't already there;
///   it just stops the model tripping over its own resolution. On the real fixtures
///   the actual shift is a few seconds, far inside the bound.
///
/// Adjusted times are marked ``Provenance/derived`` — the same standing as a
/// dead-reckoned coordinate.
///
/// ## What is refused rather than forced
///
/// - A run **not bracketed** by two distinct-time neighbours (a tie at the very
///   first or last airborne minute), or missing/zero DIST on any bracket leg, can't
///   be placed from distance and speed — it is left untouched for
///   ``DeadReckoner``'s directional-skip fallback, and reported ``Outcome/leftUnbracketed``.
/// - A run whose distance-derived spread would need **more than the window allows**
///   — members far enough apart that they could not genuinely share a minute — is
///   *inconsistent input*, not a spreading problem. It is left untouched (never
///   silently clamped) and reported ``Outcome/leftInconsistent(requiredSeconds:)``,
///   again for the fallback to carry.
///
/// The ±30 s window is also asserted after the fact (``spread(_:)`` throws
/// ``CoincidentTimeSpreadError`` if a moved time ever lands outside it). The fit
/// gate makes that unreachable — but "unreachable" is exactly the claim these OFPs
/// falsified about the old directional skip, so it is surfaced through the staged
/// import-failure path rather than trapped, and it carries the offending waypoint
/// and its shift so a failure screenshot is actionable.
public enum CoincidentTimeSpreader {

    /// Half the OFP's whole-minute quantisation: a printed minute pins the true time
    /// to ±30 s. The strict bound every adjusted time must satisfy.
    public static let roundingWindowSeconds: Double = 30.0

    /// What the spreader did with one run of consecutive same-elapsed waypoints.
    public struct Adjustment: Sendable, Hashable {
        /// The shared (printed) elapsed value, in seconds from the anchor.
        public let tieElapsedSeconds: TimeInterval
        /// The tied members' identifiers, in route order.
        public let memberIdentifiers: [String]
        public let outcome: Outcome

        public enum Outcome: Sendable, Hashable {
            /// Spread applied; `maxShiftSeconds` is the largest move any member made
            /// (strictly `< roundingWindowSeconds`).
            case spread(maxShiftSeconds: Double)
            /// Not bracketed by two distinct-time neighbours, or a bracket leg had no
            /// (or zero) DIST — cannot derive the spacing. Left untouched.
            case leftUnbracketed
            /// The distance-derived spread needed `requiredSeconds ≥ roundingWindowSeconds`,
            /// i.e. the members are too far apart to share a minute — inconsistent
            /// input. Left untouched (not clamped).
            case leftInconsistent(requiredSeconds: Double)
        }
    }

    /// Spread every maximal run of ≥2 consecutive waypoints that share an `elapsed`
    /// value, returning the adjusted waypoints and one ``Adjustment`` per run seen.
    ///
    /// Pure arithmetic on `elapsed` and `legDistanceInMeters`; no geodesy. Runs it
    /// cannot place are returned unchanged (see ``Adjustment/Outcome``).
    ///
    /// - Throws: ``CoincidentTimeSpreadError/movedOutsideRoundingWindow(identifier:shiftSeconds:)``
    ///   if a moved time ever lands ≥30 s from its printed value — see the type note.
    public static func spread(
        _ waypoints: [Waypoint]
    ) throws -> (waypoints: [Waypoint], adjustments: [Adjustment]) {
        var result = waypoints
        let printedElapsed = waypoints.map(\.elapsed)  // for the post-condition check
        var adjustments: [Adjustment] = []

        var i = 0
        while i < result.count {
            // Extend a run of exactly-equal elapsed values. Values are integer
            // minutes × 60, so exact `==` is the right test.
            var j = i
            while j + 1 < result.count, result[j + 1].elapsed == result[i].elapsed { j += 1 }
            guard j > i else {
                i += 1
                continue
            }
            adjustments.append(spreadRun(&result, i: i, j: j))
            i = j + 1
        }

        // Assert the invariant, don't merely satisfy it: every time we moved is
        // strictly within its printed rounding window. This holds by construction (the
        // fit gate in `spreadRun`), so a violation means the input is pathological or
        // this code changed — either way it is surfaced (an import error the user can
        // screenshot), never trapped, so an unusual OFP shows the error screen the whole
        // import path was built around instead of crashing a release build.
        for k in result.indices where result[k].elapsed != printedElapsed[k] {
            let shift = abs(result[k].elapsed - printedElapsed[k])
            guard shift < roundingWindowSeconds else {
                throw CoincidentTimeSpreadError.movedOutsideRoundingWindow(
                    identifier: result[k].identifier, shiftSeconds: shift)
            }
        }

        return (result, adjustments)
    }

    /// Place one run `[i...j]` (all sharing elapsed `E`) centred on `E`, spaced by
    /// cumulative leg distance at the local ground speed of the flanking bracket.
    private static func spreadRun(_ waypoints: inout [Waypoint], i: Int, j: Int) -> Adjustment {
        let tie = waypoints[i].elapsed
        let members = (i...j).map { waypoints[$0].identifier }
        func adjustment(_ outcome: Adjustment.Outcome) -> Adjustment {
            Adjustment(tieElapsedSeconds: tie, memberIdentifiers: members, outcome: outcome)
        }

        // Bracketed strictly between two distinct-time neighbours (never the terminals,
        // which are distinct by construction, but guard the ends anyway).
        guard i - 1 >= 0, j + 1 < waypoints.count else {
            return adjustment(.leftUnbracketed)
        }
        let prevTime = waypoints[i - 1].elapsed
        let nextTime = waypoints[j + 1].elapsed

        // Cumulative distance from the previous anchor across the bracket. Every leg
        // from the first member through the leg into the next anchor must carry a
        // positive DIST, or the spacing and the speed are underivable.
        var cumulative = [Double](repeating: 0, count: waypoints.count)
        for k in i...(j + 1) {
            guard let leg = waypoints[k].legDistanceInMeters, leg > 0 else {
                return adjustment(.leftUnbracketed)
            }
            cumulative[k] = cumulative[k - 1] + leg
        }
        let bracketDistance = cumulative[j + 1]
        // Local ground speed implied by the flanking legs (DIST ÷ the surrounding
        // legs' elapsed span). prevTime < E < nextTime, so the denominator is > 0.
        let speed = bracketDistance / (nextTime - prevTime)

        // Centre the extreme members symmetrically about E, so the worst-case shift is
        // as small as the spacing allows: mid = midpoint of the first and last
        // member's cumulative distance.
        let mid = (cumulative[i] + cumulative[j]) / 2
        let times = (i...j).map { tie + (cumulative[$0] - mid) / speed }
        let maxShift = max(abs(times.first! - tie), abs(times.last! - tie))

        // The fit gate (strict): if the members would need to reach ±30 s or beyond,
        // they could not genuinely share a minute — inconsistent input, left for the
        // fallback rather than clamped into a shape the data does not support.
        guard maxShift < roundingWindowSeconds else {
            return adjustment(.leftInconsistent(requiredSeconds: maxShift))
        }

        for (offset, k) in (i...j).enumerated() {
            waypoints[k].elapsed = times[offset]
            waypoints[k].provenance.elapsed = .derived
        }
        return adjustment(.spread(maxShiftSeconds: maxShift))
    }
}

/// A failure of the ``CoincidentTimeSpreader`` invariant. Thrown, not trapped, so it
/// reaches the staged import-failure screen (the plan-construction stage) rather than
/// crashing a release build on an unusual OFP.
public enum CoincidentTimeSpreadError: Error, Equatable, CustomStringConvertible {
    /// A spread waypoint's adjusted time landed `shiftSeconds` from its printed value,
    /// outside the ±``CoincidentTimeSpreader/roundingWindowSeconds`` window it must
    /// never leave. Carries the offending `identifier` and `shiftSeconds` so a failure
    /// screenshot is diagnosable without the document.
    case movedOutsideRoundingWindow(identifier: String, shiftSeconds: Double)

    public var description: String {
        switch self {
        case .movedOutsideRoundingWindow(let identifier, let shiftSeconds):
            return
                "coincident-time spread moved \(identifier) by "
                + String(format: "%.1f", shiftSeconds)
                + " s, outside its ±\(Int(CoincidentTimeSpreader.roundingWindowSeconds)) s "
                + "rounding window"
        }
    }
}
