import Foundation

/// The interpolated situation of the aircraft at one instant — the result of
/// ``FlightPlan/state(at:)``.
///
/// A derived snapshot: every field is computed from the plan at the queried time.
/// Position, altitude and track are not settable — a user-editable derived value
/// could only produce a self-contradictory model.
public struct FlightState: Sendable, Hashable, Codable {
    /// The absolute instant this state is for (UTC).
    public let time: Date
    /// Interpolated WGS84 position.
    public let coordinate: Coordinate
    /// Interpolated pressure altitude, in metres.
    public let altitudeInMeters: Double
    /// Instantaneous true track, in degrees `0..<360`.
    public let trackDegrees: Double
    /// Id of the ``UnresolvedGap`` this instant falls inside, or `nil` when the
    /// current leg runs directly between two resolved waypoints.
    ///
    /// This only *references* the gap; the gap itself (bound, spanned points)
    /// lives on ``FlightPlan/unresolvedGaps()`` — the single derived source of
    /// truth — so the two cannot drift. Resolve it with
    /// ``FlightPlan/unresolvedGap(for:)``.
    public let unresolvedGapID: UnresolvedGap.ID?
}
