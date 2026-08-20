import Foundation

/// The vertical situation recorded at a waypoint.
///
/// A real OFP annotates a row either with an assigned flight level or, on a
/// climb/descent segment, with `CLB`/`DSC` and *no level at all*. Modelling that
/// honestly means "no assigned level" is a distinct state, not `FL000`: an
/// altitude of zero would corrupt the interpolated profile. `.climbing` and
/// `.descending` therefore carry no altitude and are interpolated *through* from
/// the flanking known levels (see ``FlightPlan``).
///
/// `.ground` carries the field elevation, not zero: departure and arrival sit at
/// their runway's elevation, so the climb-out runs elevation → first level and
/// the descent runs last level → elevation.
public enum VerticalState: Sendable, Hashable, Codable {
    /// On the ground at the given field elevation (metres, MSL). A *known* altitude.
    case ground(elevationInMeters: Double)
    /// An assigned flight level in hundreds of feet (`FL370` → `.level(370)`).
    case level(Int)
    /// Climbing between levels — no assigned level in the source.
    case climbing
    /// Descending between levels — no assigned level in the source.
    case descending

    /// Feet in one flight level (a flight level is hundreds of feet).
    public static let feetPerFlightLevel = 100.0
    /// Metres in one international foot.
    public static let metersPerFoot = 0.3048

    /// The known pressure altitude in metres, or `nil` when the source assigns no
    /// level (`.climbing`/`.descending`). `.ground` and `.level` are known; a `nil`
    /// here marks a waypoint whose altitude must be interpolated from its neighbours.
    public var knownAltitudeInMeters: Double? {
        switch self {
        case .ground(let elevationInMeters):
            return elevationInMeters
        case .level(let flightLevel):
            return Double(flightLevel) * Self.feetPerFlightLevel * Self.metersPerFoot
        case .climbing, .descending:
            return nil
        }
    }

    /// Whether this state pins a known altitude (an altitude anchor for interpolation).
    public var hasKnownAltitude: Bool { knownAltitudeInMeters != nil }
}
