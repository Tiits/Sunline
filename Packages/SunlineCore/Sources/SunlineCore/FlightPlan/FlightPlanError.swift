import Foundation

/// A validation failure building or editing a ``FlightPlan``.
///
/// Validation *returns* errors rather than trapping: an editing UI needs to show
/// "elapsed time must not precede the previous waypoint" while the user is
/// mid-edit, not crash or silently reorder. Each case carries the specifics and a
/// ready-to-show ``message``.
public enum FlightPlanError: Error, Sendable, Equatable {
    /// Which end of the plan a rule concerns.
    public enum Terminal: String, Sendable, Equatable {
        case departure
        case arrival
    }

    /// Fewer than two waypoints — a plan needs at least a start and an end.
    case tooFewWaypoints(count: Int)
    /// Fewer than two waypoints carry a coordinate, so no leg can be positioned.
    case tooFewResolvedWaypoints(count: Int)
    /// The first or last waypoint has no coordinate; a terminal must be positionable.
    case unresolvedTerminal(Terminal)
    /// A waypoint's elapsed time precedes its predecessor's (not non-decreasing).
    case elapsedDecreased(atIndex: Int, previous: TimeInterval, found: TimeInterval)
    /// Two resolved waypoints share an elapsed time but sit at distinct positions —
    /// a zero-duration leg implying infinite ground speed.
    case zeroDurationBetweenDistinctCoordinates(atIndex: Int)
    /// Two consecutive resolved waypoints are coincident — a zero-length leg. The
    /// great circle is undefined there (`Geo` returns a due-north track), so it is
    /// rejected rather than passed through.
    case zeroLengthLeg(atIndex: Int)
    /// No waypoint pins a known altitude, so altitude cannot be interpolated.
    case noKnownAltitude
    /// ``FlightPlan/replacingWaypoint(id:with:)`` was given an id not in the plan.
    case waypointNotFound(id: String)

    /// A human-readable description suitable for surfacing in a UI.
    public var message: String {
        switch self {
        case .tooFewWaypoints(let count):
            return "A flight plan needs at least two waypoints (found \(count))."
        case .tooFewResolvedWaypoints(let count):
            return
                "A flight plan needs at least two waypoints with coordinates (found \(count))."
        case .unresolvedTerminal(let terminal):
            return "The \(terminal.rawValue) waypoint must have a coordinate."
        case .elapsedDecreased(let index, let previous, let found):
            return
                "Elapsed time must not precede the previous waypoint at index \(index) "
                + "(\(found) s after \(previous) s)."
        case .zeroDurationBetweenDistinctCoordinates(let index):
            return
                "Two waypoints at index \(index) share an elapsed time but different "
                + "positions (zero-duration leg)."
        case .zeroLengthLeg(let index):
            return "The leg into the waypoint at index \(index) has coincident endpoints."
        case .noKnownAltitude:
            return "At least one waypoint must have a known altitude."
        case .waypointNotFound(let id):
            return "No waypoint with id \"\(id)\" in this flight plan."
        }
    }
}
