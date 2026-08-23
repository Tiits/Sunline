import Foundation

/// Great-circle geometry between geographic coordinates. All bearings are in
/// degrees true, clockwise from north, normalised to `0..<360`; all distances
/// are in metres; `fraction` runs `0...1` from `origin` to `destination`.
///
/// Every latitude that crosses this boundary — argument or result — is WGS84
/// **geodetic** latitude, the same convention flight plans and the Solar module
/// use. A spherical conformance may use geocentric latitude as a private
/// internal representation, but geocentric latitude never appears in this
/// contract.
public protocol Geodesy: Sendable {
    /// Great-circle distance between two coordinates, in metres.
    func distance(from origin: Coordinate, to destination: Coordinate) -> Double

    /// Initial great-circle bearing (forward azimuth) from `origin` to
    /// `destination`, in degrees true, normalised to `0..<360`.
    func initialBearing(from origin: Coordinate, to destination: Coordinate) -> Double

    /// Instantaneous track (forward azimuth) of the `origin`→`destination` great
    /// circle at the point `fraction` (`0...1`) of the way along it, in degrees
    /// true, `0..<360`. By construction
    /// `track(from:to:fraction: 0) == initialBearing(from:to:)`.
    func track(from origin: Coordinate, to destination: Coordinate, fraction: Double) -> Double

    /// The coordinate reached by travelling `fraction` (`0...1`) of the way along
    /// the great-circle path from `origin` to `destination`.
    func interpolate(
        from origin: Coordinate,
        to destination: Coordinate,
        fraction: Double
    ) -> Coordinate

    /// The geodesic **direct problem**: the coordinate reached by departing `origin`
    /// on `initialBearingDegrees` (degrees true, `0..<360`) and travelling
    /// `distanceInMeters` along the great circle. The inverse of ``initialBearing``
    /// and ``distance`` — by contract, for the value it returns as `destination`,
    /// `initialBearing(from: origin, to: destination) == initialBearingDegrees` and
    /// `distance(from: origin, to: destination) == distanceInMeters` (to numerical
    /// tolerance). This is the primitive dead reckoning is built on: a named fix
    /// with no printed coordinate is placed by the direct problem from the preceding
    /// resolved point, using the OFP's printed leg track and distance.
    func destination(
        from origin: Coordinate,
        initialBearingDegrees: Double,
        distanceInMeters: Double
    ) -> Coordinate
}

/// `Geodesy` on a spherical Earth model.
///
/// Why a sphere and not the WGS84 ellipsoid — a measured, not assumed, choice.
/// Real navigation flies WGS84 geodesics. With geodetic latitude converted to
/// geocentric before it is placed on the sphere (see `flattening`), over
/// realistic flight-plan segment spacing (100–500 nm) the interpolated position
/// stays within a measured ~57 m of the true geodesic point at the same
/// fractional distance. That total is essentially all cross-track — the ~56 m
/// f·s²/(8R)·sin2φ curvature term, worst at 45°, east–west, a 500 nm leg — the
/// along-track offset having been removed by the latitude conversion (without the
/// conversion the same total is ~130 m). ~57 m of position is a ~0.0005° induced
/// solar-elevation error — roughly 30× below the ~0.016° accuracy floor of the
/// Solar module's own series — and about 0.17 s of sunset timing. The measurement
/// is reproduced by `tools/geo_reference.py` and recorded in its fixture's
/// metadata. A sphere therefore sits well inside the end-to-end error budget
/// while staying simple to read and check line by line.
///
/// Why a 3D unit-vector / slerp formulation and NOT latitude/longitude
/// interpolation. Sunline's routes cross the antimeridian and pass near the
/// poles routinely, and lat/lon interpolation fails on both: it takes the wrong
/// path across the ±180° seam and cannot represent a great circle that rounds a
/// pole. In vector form a great circle is simply the plane through the Earth's
/// centre and the two endpoints; interpolation is spherical linear interpolation
/// (slerp) within that plane — no seams, no polar singularity.
public struct SphericalGeodesy: Geodesy {
    /// Earth radius used for great-circle distance: the IUGG mean radius
    /// R₁ = (2a + b)/3 of the WGS84 ellipsoid, in metres —
    /// (2 · 6 378 137 + 6 356 752.314245) / 3 = 6 371 008.771. Only `distance`
    /// scales by it; `initialBearing`, `track` and `interpolate` are radius-
    /// independent geometry. Reused by the horizon-dip correction later, so it
    /// lives here as a named constant rather than an inline literal.
    public static let earthRadius: Double = 6_371_008.8

    /// WGS84 ellipsoid flattening, f = (a − b)/a = 1/298.257223563 = 0.00335281…,
    /// a defining constant of WGS84 (NIMA TR8350.2, "Department of Defense World
    /// Geodetic System 1984"). It drives the geodetic⇄geocentric latitude
    /// conversion below, which lets spherical great circles reproduce ellipsoidal
    /// azimuths closely — without it, treating geodetic latitude as a spherical
    /// polar angle leaves a length-independent ~0.1° azimuth error. Named and
    /// public rather than an inline literal because the horizon-dip work reuses it.
    public static let flattening: Double = 1.0 / 298.257223563

    /// Geodetic latitude (radians) → geocentric latitude (radians) on the WGS84
    /// ellipsoid: tan φ_c = (1 − e²)·tan φ, with (1 − e²) = (1 − f)². Internal:
    /// geocentric latitude is a private representation and never crosses the API.
    static func geocentricLatitude(fromGeodetic geodeticRadians: Double) -> Double {
        let oneMinusESquared = (1.0 - flattening) * (1.0 - flattening)
        return atan(oneMinusESquared * tan(geodeticRadians))
    }

    /// Geocentric latitude (radians) → geodetic latitude (radians), the exact
    /// inverse of `geocentricLatitude(fromGeodetic:)`. Internal, as above.
    static func geodeticLatitude(fromGeocentric geocentricRadians: Double) -> Double {
        let oneMinusESquared = (1.0 - flattening) * (1.0 - flattening)
        return atan(tan(geocentricRadians) / oneMinusESquared)
    }

    public init() {}

    public func distance(from origin: Coordinate, to destination: Coordinate) -> Double {
        Self.earthRadius * Vector3(origin).centralAngle(to: Vector3(destination))
    }

    public func initialBearing(from origin: Coordinate, to destination: Coordinate) -> Double {
        // The initial bearing is exactly the track at the start of the arc, so
        // route both through one implementation — the fraction-0 equality is then
        // guaranteed, not merely intended.
        track(from: origin, to: destination, fraction: 0.0)
    }

    public func track(from origin: Coordinate, to destination: Coordinate, fraction: Double)
        -> Double
    {
        let start = Vector3(origin)
        let end = Vector3(destination)
        let normal = start.cross(end)
        let normalLength = normal.length
        // Coincident or antipodal endpoints leave the great circle undefined, so
        // there is no defined track: return 0° (documented) rather than a NaN.
        // A duplicated waypoint therefore reads as a due-north track — see
        // docs/architecture.md; zero-length legs are FlightPlan's to reject.
        guard normalLength > Self.degenerateLengthThreshold else { return 0.0 }
        let unitNormal = normal.scaled(by: 1.0 / normalLength)
        let point = Self.pointOnArc(from: start, to: end, fraction: fraction)
        // Forward tangent of the start→end great circle at `point`: n × P, a unit
        // vector because both are unit and orthogonal. It is well defined at every
        // fraction, endpoints included, which is why track has no fraction-1 seam.
        let tangent = unitNormal.cross(point)
        return point.azimuth(ofTangent: tangent)
    }

    public func interpolate(
        from origin: Coordinate,
        to destination: Coordinate,
        fraction: Double
    ) -> Coordinate {
        // Return the endpoints exactly at the ends of the range — no slerp round
        // trip — so callers can rely on fraction 0 and 1 being the inputs.
        if fraction <= 0.0 { return origin }
        if fraction >= 1.0 { return destination }
        return Self.pointOnArc(from: Vector3(origin), to: Vector3(destination), fraction: fraction)
            .coordinate
    }

    public func destination(
        from origin: Coordinate,
        initialBearingDegrees: Double,
        distanceInMeters: Double
    ) -> Coordinate {
        let start = Vector3(origin)
        // Central angle subtended by the arc: distance uses the same mean radius as
        // `distance(from:to:)`, so the round trip through `distance` is exact.
        let centralAngle = distanceInMeters / Self.earthRadius
        // Initial tangent in the local **geodetic** east/north frame — the same frame
        // `azimuth(ofTangent:)` reads bearings in, so `initialBearing` inverts this.
        let bearing = initialBearingDegrees * .pi / 180.0
        let tangent = start.localTangent(bearingRadians: bearing)
        // Move along the great circle: for unit `start` and unit tangent ⟂ start, the
        // point at arc `centralAngle` is start·cos θ + tangent·sin θ.
        let point = start.scaled(by: cos(centralAngle)).adding(
            tangent.scaled(by: sin(centralAngle)))
        return point.coordinate
    }

    // MARK: - Private

    /// Below this length of `start × end` (both unit) the two directions are
    /// within ~1e-12 rad of parallel or antiparallel — coincident or antipodal
    /// endpoints, where the great circle is ill-defined. `|start × end|` is the
    /// sine of the central angle.
    private static let degenerateLengthThreshold = 1e-12

    /// The unit position `fraction` of the way along the great-circle arc from
    /// `start` to `end` (spherical linear interpolation).
    private static func pointOnArc(from start: Vector3, to end: Vector3, fraction: Double)
        -> Vector3
    {
        if fraction <= 0.0 { return start }
        if fraction >= 1.0 { return end }
        // Robust central angle: atan2(|a×b|, a·b) is accurate for small AND
        // near-π separations, unlike acos(a·b).
        let separation = start.cross(end)
        let omega = atan2(separation.length, start.dot(end))
        let sinOmega = sin(omega)
        guard sinOmega > degenerateLengthThreshold else {
            // ω≈0 (coincident) collapses to `start`. ω≈π (antipodal) has no unique
            // great circle; fall back to the normalised chord, which stays finite
            // — never NaN — though its direction is unspecified. This is outside
            // the operational domain (consecutive waypoints are hundreds of nm
            // apart, never ~antipodal); the only contract here is finiteness.
            let chord = start.scaled(by: 1.0 - fraction).adding(end.scaled(by: fraction))
            let chordLength = chord.length
            return chordLength > degenerateLengthThreshold
                ? chord.scaled(by: 1.0 / chordLength) : start
        }
        let scaleStart = sin((1.0 - fraction) * omega) / sinOmega
        let scaleEnd = sin(fraction * omega) / sinOmega
        return start.scaled(by: scaleStart).adding(end.scaled(by: scaleEnd))
    }
}

// MARK: - Geocentric unit-vector helper

/// A point on the geocentric unit sphere. A `Coordinate`'s WGS84 geodetic
/// latitude is converted to geocentric on the way in and back to geodetic on the
/// way out (see `SphericalGeodesy.geocentricLatitude(fromGeodetic:)`), so this
/// representation stays private to `Geo/`: the ellipsoid's latitude geometry is
/// carried on the sphere while the public API only ever sees geodetic angles.
/// Dot and cross are written out so the package never imports the Apple-only
/// `simd` module and keeps building and testing on Linux CI.
private struct Vector3 {
    var x: Double
    var y: Double
    var z: Double

    init(x: Double, y: Double, z: Double) {
        self.x = x
        self.y = y
        self.z = z
    }

    /// The unit vector for a geographic (WGS84 geodetic) coordinate in degrees.
    /// Geodetic latitude is converted to geocentric before it becomes the polar
    /// angle, so the sphere carries the ellipsoid's latitude geometry.
    init(_ coordinate: Coordinate) {
        let geocentricLatitudeRad = SphericalGeodesy.geocentricLatitude(
            fromGeodetic: coordinate.latitude * .pi / 180.0)
        let longitudeRad = coordinate.longitude * .pi / 180.0
        let cosLatitude = cos(geocentricLatitudeRad)
        x = cosLatitude * cos(longitudeRad)
        y = cosLatitude * sin(longitudeRad)
        z = sin(geocentricLatitudeRad)
    }

    func dot(_ other: Vector3) -> Double { x * other.x + y * other.y + z * other.z }

    func cross(_ other: Vector3) -> Vector3 {
        Vector3(
            x: y * other.z - z * other.y,
            y: z * other.x - x * other.z,
            z: x * other.y - y * other.x
        )
    }

    var length: Double { (x * x + y * y + z * z).squareRoot() }

    func scaled(by factor: Double) -> Vector3 {
        Vector3(x: x * factor, y: y * factor, z: z * factor)
    }

    func adding(_ other: Vector3) -> Vector3 {
        Vector3(x: x + other.x, y: y + other.y, z: z + other.z)
    }

    /// Central angle to `other`, in radians, via atan2(|a×b|, a·b): stable at
    /// both small and near-π separations. Exactly 0 for coincident points (no
    /// division), π for antipodal.
    func centralAngle(to other: Vector3) -> Double {
        atan2(cross(other).length, dot(other))
    }

    /// The geographic (WGS84 geodetic) coordinate for this vector: the geocentric
    /// latitude is converted back to geodetic. Longitude comes from `atan2`, so it
    /// is always in −180…180 with no antimeridian seam.
    var coordinate: Coordinate {
        let geocentricLatitudeRad = atan2(z, (x * x + y * y).squareRoot())
        return Coordinate(
            latitude: SphericalGeodesy.geodeticLatitude(fromGeocentric: geocentricLatitudeRad)
                * 180.0 / .pi,
            longitude: atan2(y, x) * 180.0 / .pi
        )
    }

    /// The azimuth (degrees true, `0..<360`) of a `tangent` vector at this point,
    /// resolved in the local **geodetic** east/north frame — the frame flight
    /// plans and the Solar module's Sun azimuth use, so the relative Sun bearing
    /// stays consistent. At a pole the frame is singular, but the result stays
    /// finite (longitude resolves to 0), matching the "finite, never NaN"
    /// contract of the degenerate cases.
    func azimuth(ofTangent tangent: Vector3) -> Double {
        let (east, north) = localGeodeticFrame()
        let degrees = atan2(tangent.dot(east), tangent.dot(north)) * 180.0 / .pi
        return degrees < 0.0 ? degrees + 360.0 : degrees
    }

    /// The unit forward tangent at this point for a great circle leaving on
    /// `bearingRadians`, resolved in the local **geodetic** east/north frame — the
    /// exact inverse of ``azimuth(ofTangent:)``. Re-orthogonalised against this
    /// point (geodetic north is not exactly tangent to the geocentric sphere) and
    /// renormalised, so the result is a unit vector orthogonal to `self`.
    func localTangent(bearingRadians: Double) -> Vector3 {
        let (east, north) = localGeodeticFrame()
        let raw = north.scaled(by: cos(bearingRadians)).adding(east.scaled(by: sin(bearingRadians)))
        let orthogonal = raw.adding(scaled(by: -raw.dot(self)))
        let length = orthogonal.length
        return length > 0 ? orthogonal.scaled(by: 1.0 / length) : raw
    }

    /// The local east/north unit vectors in the **geodetic** frame at this point.
    private func localGeodeticFrame() -> (east: Vector3, north: Vector3) {
        let longitudeRad = atan2(y, x)
        let geodeticLatitudeRad = SphericalGeodesy.geodeticLatitude(
            fromGeocentric: atan2(z, (x * x + y * y).squareRoot()))
        let sinLongitude = sin(longitudeRad)
        let cosLongitude = cos(longitudeRad)
        let sinLatitude = sin(geodeticLatitudeRad)
        let cosLatitude = cos(geodeticLatitudeRad)
        let east = Vector3(x: -sinLongitude, y: cosLongitude, z: 0.0)
        let north = Vector3(
            x: -sinLatitude * cosLongitude,
            y: -sinLatitude * sinLongitude,
            z: cosLatitude
        )
        return (east, north)
    }
}
