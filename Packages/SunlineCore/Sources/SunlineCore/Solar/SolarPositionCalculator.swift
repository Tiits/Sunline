import Foundation

/// The Sun's geometric position as seen from a point on Earth.
public struct SunPosition: Sendable, Hashable, Codable {
    /// Geometric (airless) altitude above the horizon, in degrees; negative
    /// below the horizon. No atmospheric refraction is applied — add
    /// `SolarEphemeris.refraction(trueAltitudeDegrees:)` for the apparent
    /// altitude.
    public var altitude: Double

    /// Azimuth in degrees true, clockwise from north, normalised to `0..<360`.
    public var azimuth: Double

    public init(altitude: Double, azimuth: Double) {
        self.altitude = altitude
        self.azimuth = azimuth
    }
}

/// Computes the Sun's geometric position for a location and instant.
///
/// This stays a protocol so that event-finding logic can be exercised against a
/// controllable fake Sun in tests. It intentionally exposes *only* solar
/// position: refraction and any observer-height / horizon-dip correction are
/// observer geometry and belong to the caller, not to a solar-position type.
public protocol SolarPositionCalculator: Sendable {
    /// The Sun's geometric (unrefracted) position from `coordinate` at `date`,
    /// which is interpreted in UTC. Refraction and horizon dip are deliberately
    /// not folded in.
    func geometricPosition(at coordinate: Coordinate, date: Date) -> SunPosition
}

/// A `SolarPositionCalculator` based on standard astronomical algorithms.
public struct AstronomicalSolarCalculator: SolarPositionCalculator {
    public init() {}

    public func geometricPosition(at coordinate: Coordinate, date: Date) -> SunPosition {
        // TODO: implement via the Meeus / NOAA solar series.
        fatalError("AstronomicalSolarCalculator.geometricPosition(at:date:) is not implemented yet")
    }
}
