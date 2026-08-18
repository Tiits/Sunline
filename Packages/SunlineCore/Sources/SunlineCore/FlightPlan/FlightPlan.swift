import Foundation

/// An ordered sequence of waypoints describing a planned flight.
///
/// Waypoints are expected to be in chronological order, i.e. by increasing
/// ``Waypoint/estimatedTimeOfArrival``.
public struct FlightPlan: Sendable, Hashable, Codable {
    /// Optional route identifier, e.g. a flight number.
    public var name: String?

    /// The waypoints of the route, in chronological order.
    public var waypoints: [Waypoint]

    public init(name: String? = nil, waypoints: [Waypoint]) {
        self.name = name
        self.waypoints = waypoints
    }

    /// The first waypoint, if any.
    public var departure: Waypoint? { waypoints.first }

    /// The last waypoint, if any.
    public var arrival: Waypoint? { waypoints.last }
}
