import Foundation

/// One airport's position and field elevation, keyed by its ICAO location indicator.
public struct AirportRecord: Sendable, Equatable {
    /// ICAO location indicator, e.g. `LSZH`.
    public var icao: String
    /// Reference-point coordinate (WGS84 geodetic, N/E positive).
    public var coordinate: Coordinate
    /// Field elevation in feet, or `nil` when the source leaves it blank.
    public var elevationFeet: Int?

    public init(icao: String, coordinate: Coordinate, elevationFeet: Int?) {
        self.icao = icao
        self.coordinate = coordinate
        self.elevationFeet = elevationFeet
    }
}

/// Resolves an ICAO code to an ``AirportRecord``.
///
/// Kept a protocol for the same reason `Geodesy` and `SolarPositionCalculator`
/// are: the reconciler depends on the capability, not on the bundled table, so a
/// test can inject a two-airport fake and a future import UI can layer a
/// user-supplied override on top of ``BundledAirportTable``.
public protocol AirportResolver: Sendable {
    /// The record for `icao`, or `nil` if this resolver does not know it.
    func airport(icao: String) -> AirportRecord?
}
