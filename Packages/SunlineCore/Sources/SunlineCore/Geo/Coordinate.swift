import Foundation

/// A geographic position on the WGS-84 ellipsoid.
public struct Coordinate: Sendable, Hashable, Codable {
    /// Latitude in degrees, positive north. Valid range: `-90...90`.
    public var latitude: Double

    /// Longitude in degrees, positive east. Valid range: `-180...180`.
    public var longitude: Double

    public init(latitude: Double, longitude: Double) {
        self.latitude = latitude
        self.longitude = longitude
    }
}
