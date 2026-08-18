import Foundation

/// Great-circle geometry between geographic coordinates.
public protocol Geodesy: Sendable {
    /// Initial great-circle bearing from `origin` to `destination`,
    /// in degrees true, normalised to `0..<360`.
    func initialBearing(from origin: Coordinate, to destination: Coordinate) -> Double

    /// Great-circle distance between two coordinates, in meters.
    func distance(from origin: Coordinate, to destination: Coordinate) -> Double

    /// The coordinate reached by travelling `fraction` (`0...1`) of the way
    /// along the great-circle path from `origin` to `destination`.
    func interpolate(
        from origin: Coordinate,
        to destination: Coordinate,
        fraction: Double
    ) -> Coordinate
}

/// `Geodesy` on a spherical Earth model.
public struct SphericalGeodesy: Geodesy {
    /// Mean Earth radius (IUGG), in meters.
    public static let earthRadius: Double = 6_371_008.8

    public init() {}

    public func initialBearing(from origin: Coordinate, to destination: Coordinate) -> Double {
        // TODO: implement great-circle initial bearing (atan2 of the spherical triangle).
        fatalError("SphericalGeodesy.initialBearing(from:to:) is not implemented yet")
    }

    public func distance(from origin: Coordinate, to destination: Coordinate) -> Double {
        // TODO: implement haversine great-circle distance.
        fatalError("SphericalGeodesy.distance(from:to:) is not implemented yet")
    }

    public func interpolate(
        from origin: Coordinate,
        to destination: Coordinate,
        fraction: Double
    ) -> Coordinate {
        // TODO: implement spherical (slerp) interpolation along the great circle.
        fatalError("SphericalGeodesy.interpolate(from:to:fraction:) is not implemented yet")
    }
}
