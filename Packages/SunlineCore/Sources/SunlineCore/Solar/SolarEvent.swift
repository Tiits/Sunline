import Foundation

/// The kind of solar horizon crossing observed along the route.
public enum SolarEventKind: String, Sendable, Codable, CaseIterable {
    case sunrise
    case sunset
}

/// A sunrise or sunset encountered during the flight.
public struct SolarEvent: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID

    /// Whether this is a sunrise or a sunset.
    public var kind: SolarEventKind

    /// When the event occurs, in UTC.
    public var time: Date

    /// Where the aircraft is when the event occurs.
    public var coordinate: Coordinate

    /// Bearing to the Sun relative to the aircraft track, in degrees `0..<360`
    /// (0 = dead ahead, 90 = right wing, 180 = astern, 270 = left wing).
    public var relativeBearing: Double

    public init(
        id: UUID = UUID(),
        kind: SolarEventKind,
        time: Date,
        coordinate: Coordinate,
        relativeBearing: Double
    ) {
        self.id = id
        self.kind = kind
        self.time = time
        self.coordinate = coordinate
        self.relativeBearing = relativeBearing
    }
}
