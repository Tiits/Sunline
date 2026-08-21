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

/// A point on the plain unit sphere — geodetic latitude and longitude taken directly as
/// spherical angles, with **no** geodetic⇄geocentric flattening. That matches
/// ``OrthographicProjection`` and the terminator's `elevation = 90° − distance`
/// identity, and is deliberately *not* the geocentric vector used inside
/// ``SphericalGeodesy`` (the two never mix). Kept minimal — dot/cross written out — so
/// the package needs no `simd` and keeps building on Linux CI.
struct SphereVector: Hashable {
    var x: Double
    var y: Double
    var z: Double

    init(x: Double, y: Double, z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    /// The unit vector of a geographic coordinate, latitude/longitude used directly as
    /// spherical angles.
    init(_ coordinate: Coordinate) {
        let latitude = coordinate.latitude * .pi / 180.0
        let longitude = coordinate.longitude * .pi / 180.0
        let cosLatitude = cos(latitude)
        self.x = cosLatitude * cos(longitude)
        self.y = cosLatitude * sin(longitude)
        self.z = sin(latitude)
    }

    func dot(_ other: SphereVector) -> Double { x * other.x + y * other.y + z * other.z }

    func cross(_ other: SphereVector) -> SphereVector {
        SphereVector(
            x: y * other.z - z * other.y,
            y: z * other.x - x * other.z,
            z: x * other.y - y * other.x
        )
    }

    func adding(_ other: SphereVector) -> SphereVector {
        SphereVector(x: x + other.x, y: y + other.y, z: z + other.z)
    }

    var length: Double { (x * x + y * y + z * z).squareRoot() }

    /// The unit vector in this direction, or `nil` when the length is too small to
    /// normalise (the two directions that defined it were parallel).
    func normalized() -> SphereVector? {
        let magnitude = length
        guard magnitude > 1e-15 else { return nil }
        return SphereVector(x: x / magnitude, y: y / magnitude, z: z / magnitude)
    }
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
    /// straight down at.
    public let center: Coordinate

    /// How far below zero `cos(c)` may fall and still count as the visible rim, so a
    /// point exactly 90° away is kept despite floating-point rounding. Points a real
    /// distance past 90° round well past this and are culled.
    static let rimTolerance = 1e-9

    /// The projection's orthonormal frame at `center`: the outward normal (`centerVector`,
    /// toward the viewer) and the local east/north axes of the disc. `project` is then
    /// three dot products, and the hemisphere clip shares the very same frame — so land
    /// and terminator cannot drift apart in how they place a point.
    let centerVector: SphereVector
    let eastVector: SphereVector
    let northVector: SphereVector

    public init(center: Coordinate) {
        self.center = center
        let latitude = center.latitude * .pi / 180.0
        let longitude = center.longitude * .pi / 180.0
        let sinLatitude = sin(latitude)
        let cosLatitude = cos(latitude)
        let sinLongitude = sin(longitude)
        let cosLongitude = cos(longitude)
        self.centerVector = SphereVector(
            x: cosLatitude * cosLongitude, y: cosLatitude * sinLongitude, z: sinLatitude)
        self.eastVector = SphereVector(x: -sinLongitude, y: cosLongitude, z: 0.0)
        self.northVector = SphereVector(
            x: -sinLatitude * cosLongitude, y: -sinLatitude * sinLongitude, z: cosLatitude)
    }

    /// Project `coordinate` onto the disc, or `nil` when it lies on the far
    /// hemisphere (angular distance from `center` greater than 90°). A point exactly
    /// 90° away lands on the rim (`radius == 1`) and is kept — the horizon is visible.
    ///
    /// The projected radius equals the sine of the angular distance from the centre,
    /// so points bunch toward the rim exactly as a real globe foreshortens near its
    /// limb.
    public func project(_ coordinate: Coordinate) -> ProjectedPoint? {
        project(SphereVector(coordinate))
    }

    /// Project a unit-sphere vector, or `nil` when it is on the far hemisphere. The
    /// point-of-truth for `project(_:)` and the shared hemisphere clip alike.
    func project(_ vector: SphereVector) -> ProjectedPoint? {
        guard vector.dot(centerVector) >= -Self.rimTolerance else { return nil }
        return projectIgnoringCull(vector)
    }

    /// Cosine of the angular distance from the centre — non-negative on the visible
    /// hemisphere, zero exactly on the limb.
    func cosCentralAngle(_ vector: SphereVector) -> Double { vector.dot(centerVector) }

    /// Project a vector onto the disc plane without the visibility check, for a point
    /// already known to sit on the limb (`cosCentralAngle ≈ 0`), where rounding could
    /// otherwise nudge it a hair past the cull threshold.
    func projectIgnoringCull(_ vector: SphereVector) -> ProjectedPoint {
        ProjectedPoint(x: vector.dot(eastVector), y: vector.dot(northVector))
    }
}
