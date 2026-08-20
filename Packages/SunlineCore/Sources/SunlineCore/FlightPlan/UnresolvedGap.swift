import Foundation

/// A bound on the position error introduced by interpolating across one or more
/// unresolved (coordinate-less) waypoints.
///
/// Between two resolved waypoints the model draws a single great-circle chord.
/// When unresolved fixes lie between them, the aircraft actually flies a longer
/// routed path, and the true track bows away from that chord. A path of summed
/// length `L` between two points a direct distance `D` apart lies inside the
/// ellipse with those points as foci, so its maximum deviation from the straight
/// line is at most `√(L² − D²) / 2`.
///
/// This is derived, never stored at import: a user-supplied coordinate resolves a
/// gap and an edited time changes `L`/`D`, so ``FlightPlan`` recomputes the list
/// from its current waypoints.
public struct UnresolvedGap: Sendable, Hashable, Codable, Identifiable {
    /// Metres in one nautical mile.
    public static let metersPerNauticalMile = 1852.0

    /// Stable id of the resolved waypoint entering the gap.
    public let fromID: String
    /// Stable id of the resolved waypoint leaving the gap.
    public let toID: String
    /// Identifier of the entering resolved waypoint.
    public let fromIdentifier: String
    /// Identifier of the leaving resolved waypoint.
    public let toIdentifier: String
    /// Identifiers of the unresolved waypoints spanned, in order.
    public let spannedIdentifiers: [String]
    /// `L` — summed leg distances across the gap, in metres (the DIST column,
    /// present even for coordinate-less rows).
    public let pathLengthInMeters: Double
    /// `D` — great-circle distance between the flanking resolved waypoints, in metres.
    public let directDistanceInMeters: Double

    /// `√(L² − D²) / 2`, in metres: the maximum deviation of the true routed path
    /// from the interpolated chord.
    ///
    /// This is a **worst case**, assuming an adversarial path that bows as far as
    /// the ellipse allows; it overstates the uncertainty for a near-straight
    /// routing (the bound grows as `√(2·D·ΔL)`, so even a 1.5% detour over a long
    /// leg reads as tens of nautical miles). Its value is *comparative* — the
    /// baseline that dead reckoning, when it lands, must measurably beat.
    public let maxDeviationInMeters: Double

    /// `false` when the summed leg distances `L` came out shorter than the direct
    /// distance `D` — a self-inconsistent transcription. The bound is then clamped
    /// to zero rather than returning `NaN`; a `false` here means "surface the input
    /// problem", not "zero uncertainty".
    public let isConsistent: Bool

    /// Stable id: `"<fromID>→<toID>"`. Matches ``FlightState/unresolvedGapID``.
    public var id: String { "\(fromID)→\(toID)" }

    /// ``maxDeviationInMeters`` expressed in nautical miles, the unit the event
    /// finder reasons in.
    public var maxDeviationInNauticalMiles: Double {
        maxDeviationInMeters / Self.metersPerNauticalMile
    }

    /// Builds a gap, computing the bound from `L` and `D` (clamped when `L < D`).
    init(
        fromID: String,
        toID: String,
        fromIdentifier: String,
        toIdentifier: String,
        spannedIdentifiers: [String],
        pathLengthInMeters: Double,
        directDistanceInMeters: Double
    ) {
        self.fromID = fromID
        self.toID = toID
        self.fromIdentifier = fromIdentifier
        self.toIdentifier = toIdentifier
        self.spannedIdentifiers = spannedIdentifiers
        self.pathLengthInMeters = pathLengthInMeters
        self.directDistanceInMeters = directDistanceInMeters
        let consistent = pathLengthInMeters >= directDistanceInMeters
        self.isConsistent = consistent
        self.maxDeviationInMeters =
            consistent
            ? (pathLengthInMeters * pathLengthInMeters
                - directDistanceInMeters * directDistanceInMeters).squareRoot() / 2.0
            : 0.0
    }
}
