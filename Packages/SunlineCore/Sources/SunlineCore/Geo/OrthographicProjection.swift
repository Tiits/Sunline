import Foundation

/// A point projected onto the orthographic map plane: unit-sphere coordinates with
/// `x` pointing east and `y` pointing north of the projection centre, so the whole
/// visible hemisphere fills the unit disc `x² + y² ≤ 1`. Pixel scale and the screen's
/// downward-`y` flip are the renderer's business, not this value's.
public struct ProjectedPoint: Sendable, Hashable, Codable {
    public var x: Double
    public var y: Double

    public init(x: Double, y: Double) {
        self.x = x
        self.y = y
    }

    /// Distance from the disc centre, `0` at the centre and `1` on the rim.
    public var radius: Double { (x * x + y * y).squareRoot() }
}

/// Orthographic projection of the globe onto a plane — the view from infinitely far
/// away looking straight down at `center`.
///
/// Chosen for the route map because great circles look like the straight-ish arcs they
/// are, the day/night terminator projects to a single closed curve, and polar routes
/// hold together — none of which survives Mercator or an equirectangular grid. The
/// price is that only one hemisphere is visible at a time, so the far hemisphere must
/// be culled: ``project(_:)`` returns `nil` there.
///
/// Latitude and longitude are treated as spherical angles (no ellipsoidal flattening).
/// That is deliberate and consistent with the rest of the map layer: the terminator's
/// `elevation = 90° − distance` identity is spherical in geodetic latitude, and the
/// ~0.2° flattening it ignores is far below one screen pixel on a hand-held globe.
public struct OrthographicProjection: Sendable, Hashable {
    /// The coordinate at the centre of the visible disc — the point the viewer looks
    /// straight down at. Fixed for the life of a map so the land can be projected once.
    public let center: Coordinate

    /// How far below zero `cos(c)` may fall and still count as the visible rim, so a
    /// point exactly 90° away is kept despite floating-point rounding. Points a real
    /// distance past 90° round well past this and are culled.
    private static let rimTolerance = 1e-9

    private let sinCenterLatitude: Double
    private let cosCenterLatitude: Double
    private let centerLongitudeRadians: Double

    public init(center: Coordinate) {
        self.center = center
        let latitude = center.latitude * .pi / 180.0
        self.sinCenterLatitude = sin(latitude)
        self.cosCenterLatitude = cos(latitude)
        self.centerLongitudeRadians = center.longitude * .pi / 180.0
    }

    /// Project `coordinate` onto the disc, or `nil` when it lies on the far
    /// hemisphere (angular distance from `center` greater than 90°). A point exactly
    /// 90° away lands on the rim (`radius == 1`) and is kept — the horizon is visible.
    ///
    /// The projected radius equals the sine of the angular distance from the centre,
    /// so points bunch toward the rim exactly as a real globe foreshortens near its
    /// limb.
    public func project(_ coordinate: Coordinate) -> ProjectedPoint? {
        let latitude = coordinate.latitude * .pi / 180.0
        let deltaLongitude = coordinate.longitude * .pi / 180.0 - centerLongitudeRadians
        let sinLatitude = sin(latitude)
        let cosLatitude = cos(latitude)
        let cosDeltaLongitude = cos(deltaLongitude)

        // Cosine of the angular distance from the centre (the standard c). Negative on
        // the far hemisphere, which orthographic cannot show, so cull it. The small
        // tolerance keeps the rim (exactly 90° away, where rounding can nudge this a
        // hair below zero) rather than dropping it — the horizon is visible.
        let cosCentralAngle =
            sinCenterLatitude * sinLatitude
            + cosCenterLatitude * cosLatitude * cosDeltaLongitude
        guard cosCentralAngle >= -Self.rimTolerance else { return nil }

        return ProjectedPoint(
            x: cosLatitude * sin(deltaLongitude),
            y: cosCenterLatitude * sinLatitude
                - sinCenterLatitude * cosLatitude * cosDeltaLongitude
        )
    }
}
