import Foundation

/// A single point along a planned flight: where the aircraft is, when it is
/// there, and at what altitude.
public struct Waypoint: Sendable, Hashable, Identifiable, Codable {
    /// Number of feet in one flight level (a flight level is expressed in
    /// hundreds of feet, e.g. `FL350` == 35 000 ft).
    public static let feetPerFlightLevel = 100.0

    /// Meters in one international foot.
    public static let metersPerFoot = 0.3048

    public var id: UUID

    /// Optional human-readable identifier, e.g. an ICAO fix name.
    public var name: String?

    /// Geographic position of the waypoint.
    public var coordinate: Coordinate

    /// Estimated time of arrival overhead the waypoint, in UTC.
    public var estimatedTimeOfArrival: Date

    /// Flight level in hundreds of feet (e.g. `350` for `FL350`).
    public var flightLevel: Int

    public init(
        id: UUID = UUID(),
        name: String? = nil,
        coordinate: Coordinate,
        estimatedTimeOfArrival: Date,
        flightLevel: Int
    ) {
        self.id = id
        self.name = name
        self.coordinate = coordinate
        self.estimatedTimeOfArrival = estimatedTimeOfArrival
        self.flightLevel = flightLevel
    }

    /// Pressure altitude of the flight level, in meters.
    public var altitudeInMeters: Double {
        Double(flightLevel) * Self.feetPerFlightLevel * Self.metersPerFoot
    }
}
