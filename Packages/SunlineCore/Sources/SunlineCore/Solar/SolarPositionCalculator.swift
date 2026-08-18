import Foundation

/// The Sun's apparent position as seen from a point on Earth.
public struct SunPosition: Sendable, Hashable, Codable {
    /// Altitude above the horizon, in degrees (negative below the horizon).
    public var altitude: Double

    /// Azimuth in degrees true, normalised to `0..<360`.
    public var azimuth: Double

    public init(altitude: Double, azimuth: Double) {
        self.altitude = altitude
        self.azimuth = azimuth
    }
}

/// Computes the Sun's position and the altitude-corrected horizon used to
/// determine sunrise and sunset timing at cruise.
public protocol SolarPositionCalculator: Sendable {
    /// The Sun's apparent position from `coordinate` at `date`.
    func sunPosition(at coordinate: Coordinate, date: Date) -> SunPosition

    /// The geometric horizon dip for an observer at `altitudeInMeters`, in
    /// degrees. Because the horizon falls away with height, sunrise happens
    /// earlier and sunset later than at sea level; this correction captures
    /// that effect.
    func horizonDip(altitudeInMeters: Double) -> Double
}

/// A `SolarPositionCalculator` based on standard astronomical algorithms.
public struct AstronomicalSolarCalculator: SolarPositionCalculator {
    public init() {}

    public func sunPosition(at coordinate: Coordinate, date: Date) -> SunPosition {
        // TODO: implement solar position (e.g. the NOAA / Meeus algorithm).
        fatalError("AstronomicalSolarCalculator.sunPosition(at:date:) is not implemented yet")
    }

    public func horizonDip(altitudeInMeters: Double) -> Double {
        // TODO: implement horizon dip from observer height above the surface.
        fatalError(
            "AstronomicalSolarCalculator.horizonDip(altitudeInMeters:) is not implemented yet")
    }
}
