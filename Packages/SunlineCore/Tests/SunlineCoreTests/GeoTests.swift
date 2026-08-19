import Foundation
import Testing

@testable import SunlineCore

/// Validation of `SphericalGeodesy` against an independent WGS84 geodesic
/// reference (geographiclib / Karney) plus targeted and reference-free
/// self-consistency checks.
///
/// Two families of test, with deliberately different purposes:
///
///   * **Fixture tests** measure how far the SPHERE sits from the true WGS84
///     ELLIPSOID. Their bounds are set just above the *measured* sphere-vs-WGS84
///     gap; that gap is a modelling difference (documented on `SphericalGeodesy`
///     and quantified in the fixture metadata), not implementation error, and it
///     grows with segment length. These catch gross bugs — notably lat/lon
///     interpolation, which blows the antimeridian and near-polar rows far past
///     any bound — and guard the sphere from drifting further from WGS84.
///
///   * **Self-consistency tests** need no reference and carry near-machine-
///     precision bounds. They pin the slerp parameterisation and the track
///     formula independently of the fixture, so a subtle interpolation bug that
///     hides under the loose sphere-vs-WGS84 tolerances still trips here.
@Suite("Geo")
struct GeoTests {
    private static let geodesy = SphericalGeodesy()

    // MARK: - Existing smoke tests

    @Test("Coordinate stores its components")
    func coordinateStoresComponents() {
        let heathrow = Coordinate(latitude: 51.4700, longitude: -0.4543)
        #expect(heathrow.latitude == 51.4700)
        #expect(heathrow.longitude == -0.4543)
    }

    @Test("SphericalGeodesy exposes a plausible Earth radius")
    func earthRadiusIsPlausible() {
        #expect(SphericalGeodesy.earthRadius > 6_300_000)
        #expect(SphericalGeodesy.earthRadius < 6_400_000)
    }

    // MARK: - Fixture model

    private struct Fixture: Decodable {
        struct Meta: Decodable {
            let geographiclibVersion: String
            let ellipsoid: String
        }
        struct LatLon: Decodable {
            let lat: Double
            let lon: Double
            var coordinate: Coordinate { Coordinate(latitude: lat, longitude: lon) }
        }
        struct Point: Decodable {
            let fraction: Double
            let lat: Double
            let lon: Double
            let trackDeg: Double
            var coordinate: Coordinate { Coordinate(latitude: lat, longitude: lon) }
        }
        struct Segment: Decodable {
            let name: String
            let category: String
            let origin: LatLon
            let destination: LatLon
            let geodesicDistanceM: Double
            let geodesicDistanceNm: Double
            let initialBearingDeg: Double
            let finalBearingDeg: Double
            let points: [Point]
        }
        let metadata: Meta
        let segments: [Segment]
    }

    private static let fixture: Fixture = {
        guard
            let url = Bundle.module.url(
                forResource: "geo_reference", withExtension: "json", subdirectory: "Fixtures")
                ?? Bundle.module.url(forResource: "geo_reference", withExtension: "json")
        else {
            fatalError("geo_reference.json fixture not found in test bundle")
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        // swift-format-ignore
        return try! decoder.decode(Fixture.self, from: try! Data(contentsOf: url))
    }()

    /// Segments at or below this length are the operational interpolation regime:
    /// real flight-plan waypoints sit 100–500 nm apart, so a single leg is never
    /// transoceanic. The longer fixture legs are stress rows that exercise the
    /// sphere-model gap growing as length²; they are bounded separately. The
    /// cutoff carries a margin over 500 nm so that nominal-500 nm legs, which the
    /// generator lands a few mm above 500 nm via its Direct→Inverse round trip,
    /// still count as operational; the next-longest fixture leg is 667 nm.
    private static let operationalSegmentLengthNm = 520.0

    // MARK: - Deviation tolerances (measured against geographiclib 2.1 / WGS84)
    //
    // Every bound is set just above the value actually measured (recorded beside
    // it), per the CLAUDE.md "measure first, then bound" rule, with the mean
    // asserted alongside the max where the mean is the sensitive regressor. The
    // fixture bounds are loose only because the SPHERE genuinely differs from
    // WGS84 by that much — a modelling difference, documented on SphericalGeodesy
    // and quantified in the fixture metadata — not implementation error. The
    // reference-free self-consistency bounds are at machine precision and are the
    // true implementation-bug detectors. All figures are with the geodetic→
    // geocentric latitude conversion in `SphericalGeodesy`; without it the bearing
    // and position errors are several times larger and length-independent.
    //
    // Distance: the sphere's single mean radius still cannot match the ellipsoid's
    // normal (east-west) and meridional (north-south) radii of curvature at once.
    // The geodetic→geocentric conversion corrects the latitude-angle part — it
    // flips the equator-crossing meridian row from +0.51% to −0.09% — leaving a
    // ~0.22% residual set by the radius choice, worst on the near-polar leg. E-W
    // equatorial legs run on the transverse radius N = a, which is +0.11% above
    // the mean radius, so they err the other way (~0.11% short).
    private static let distanceRelativeMax = 0.0023  // measured 0.2180%
    private static let distanceRelativeMean = 0.0007  // measured |bias| 0.0529%
    //
    // Bearing: sphere-vs-WGS84 forward-azimuth difference, largest on the ~3000 nm
    // transoceanic rows; ~0.08° = 5′, far inside the whole-degree bearing display.
    private static let initialBearingMaxDeg = 0.085  // measured 0.0794°
    private static let initialBearingMeanDeg = 0.011  // measured |bias| 0.0095°
    private static let finalTrackVsReferenceMaxDeg = 0.085  // measured 0.0836°
    private static let trackVsReferenceMaxDeg = 0.085  // measured 0.0836°
    // Operational-length (≤520 nm) bearing — the consequential guard. With the
    // geocentric conversion the azimuth error is no longer a length-independent
    // latitude offset, so it scales ~linearly with leg length and the operational
    // floor is ~6× below the global one. This feeds the relative Sun bearing the
    // user reads, so it gets its own tight bound.
    private static let initialBearingOperationalMaxDeg = 0.015  // measured 0.0139°
    private static let initialBearingOperationalMeanDeg = 0.006  // measured |bias| 0.0050°
    private static let trackOperationalMaxDeg = 0.015  // measured 0.0140°
    //
    // Interpolation: same-fraction position gap to the true geodesic point.
    // Operational (≤520 nm) legs — the spacing the app actually interpolates —
    // agree to ~57 m; with the geocentric conversion this is essentially pure
    // cross-track (the ~56 m f·s²/(8R)·sin2φ curvature term), the along-track
    // parameterisation offset having been removed. The global bound absorbs the
    // transoceanic stress rows, where the gap grows as length² (worst: the 2999 nm
    // JFK→LHR leg); it is a coarse guard, whereas a lat/lon-interpolation bug is
    // caught tightly by arc-length linearity below.
    private static let interpolationOperationalMaxM = 58.0  // measured 56.56 m
    private static let interpolationOperationalMeanM = 13.0  // measured 12.07 m
    private static let interpolationGlobalMaxM = 2_150.0  // measured 2086.21 m
    //
    // Reference-free self-consistency — machine precision, the real bug detectors:
    private static let arcLengthConsistencyMaxM = 1e-8  // measured 3.03e-9 m
    private static let finalTrackConsistencyMaxDeg = 1e-12  // measured 5.68e-14°
    // Geodetic→geocentric→geodetic latitude conversion is the identity:
    private static let latitudeRoundTripMaxDeg = 1e-12  // measured 1.42e-14°

    // MARK: - Fixture: distance

    @Test("Great-circle distance tracks the WGS84 geodesic length")
    func distanceMatchesReference() {
        var relative = Deviations()  // signed (sphere − geodesic) / geodesic
        var worstName = ""
        var worstRel = 0.0
        for segment in Self.fixture.segments {
            let sphere = Self.geodesy.distance(
                from: segment.origin.coordinate, to: segment.destination.coordinate)
            let rel = (sphere - segment.geodesicDistanceM) / segment.geodesicDistanceM
            relative.add(rel)
            if abs(rel) > worstRel {
                worstRel = abs(rel)
                worstName = segment.name
            }
        }
        print(
            """
            [Geo] distance vs geographiclib \(Self.fixture.metadata.geographiclibVersion), \
            \(Self.fixture.segments.count) segments:
              relative  max=\(relative.formattedMaxPercent)  bias=\(relative.formattedBiasPercent) \
            (worst: \(worstName))
            """
        )
        // Loose because the sphere's radius cannot match the ellipsoid's east-west
        // and north-south radii at once; this is the O(f) sphere-vs-WGS84 distance
        // difference, not error. Guards gross radius/formula mistakes.
        #expect(relative.maxAbsolute < Self.distanceRelativeMax)
        #expect(abs(relative.meanSigned) < Self.distanceRelativeMean)
    }

    // MARK: - Fixture: initial bearing, final track, track along the arc

    @Test("Initial bearing and along-arc track track the WGS84 geodesic azimuths")
    func bearingsMatchReference() {
        var initialBearing = Deviations()
        var finalTrack = Deviations()
        var trackAlong = Deviations()  // every interior fraction
        var initialBearingOperational = Deviations()  // legs ≤ operational length
        var trackAlongOperational = Deviations()  // …every fraction on those legs

        for segment in Self.fixture.segments {
            let origin = segment.origin.coordinate
            let destination = segment.destination.coordinate
            let isOperational = segment.geodesicDistanceNm <= Self.operationalSegmentLengthNm

            let initialDeviation = signedAngleDifference(
                Self.geodesy.initialBearing(from: origin, to: destination),
                segment.initialBearingDeg)
            initialBearing.add(initialDeviation)
            if isOperational { initialBearingOperational.add(initialDeviation) }

            finalTrack.add(
                signedAngleDifference(
                    Self.geodesy.track(from: origin, to: destination, fraction: 1.0),
                    segment.finalBearingDeg))

            for point in segment.points {
                let deviation = signedAngleDifference(
                    Self.geodesy.track(from: origin, to: destination, fraction: point.fraction),
                    point.trackDeg)
                trackAlong.add(deviation)
                if isOperational { trackAlongOperational.add(deviation) }
            }
        }

        print(
            """
            [Geo] bearing vs geographiclib, \(Self.fixture.segments.count) segments:
              initial bearing         max=\(initialBearing.formattedMax)°  bias=\(initialBearing.formattedBias)°
              final track             max=\(finalTrack.formattedMax)°  bias=\(finalTrack.formattedBias)°
              track along arc         max=\(trackAlong.formattedMax)°  bias=\(trackAlong.formattedBias)°
              initial bearing ≤\(Int(Self.operationalSegmentLengthNm)) nm  max=\
            \(initialBearingOperational.formattedMax)°  bias=\(initialBearingOperational.formattedBias)°
              track along ≤\(Int(Self.operationalSegmentLengthNm)) nm      max=\
            \(trackAlongOperational.formattedMax)°  bias=\(trackAlongOperational.formattedBias)°
            """
        )
        // Global sphere-vs-WGS84 azimuth difference grows with leg length, largest
        // on the transoceanic stress rows: a coarse guard.
        #expect(initialBearing.maxAbsolute < Self.initialBearingMaxDeg)
        #expect(abs(initialBearing.meanSigned) < Self.initialBearingMeanDeg)
        #expect(finalTrack.maxAbsolute < Self.finalTrackVsReferenceMaxDeg)
        #expect(trackAlong.maxAbsolute < Self.trackVsReferenceMaxDeg)
        // Operational-length bound — the consequential one. Bearing feeds the
        // relative Sun bearing the user reads, and (with the geocentric latitude
        // conversion) azimuth divergence scales ~linearly with leg length, so the
        // ~0.08° global bound would hide a large regression in the 100–500 nm
        // regime the app actually flies. Bound tight to the operational floor for
        // both the endpoint bearing and every along-leg track.
        #expect(initialBearingOperational.maxAbsolute < Self.initialBearingOperationalMaxDeg)
        #expect(abs(initialBearingOperational.meanSigned) < Self.initialBearingOperationalMeanDeg)
        #expect(trackAlongOperational.maxAbsolute < Self.trackOperationalMaxDeg)
    }

    // MARK: - Fixture: interpolated points

    @Test("Interpolated points lie on the WGS84 geodesic within the sphere-model gap")
    func interpolationMatchesReference() {
        var operational = Deviations()  // segments ≤ 500 nm, in metres
        var global = Deviations()  // all segments, in metres
        var worstName = ""
        var worstMetres = 0.0

        for segment in Self.fixture.segments {
            let origin = segment.origin.coordinate
            let destination = segment.destination.coordinate
            let isOperational = segment.geodesicDistanceNm <= Self.operationalSegmentLengthNm
            for point in segment.points {
                let here = Self.geodesy.interpolate(
                    from: origin, to: destination, fraction: point.fraction)
                // Position gap measured with the sphere's own distance; over a few
                // km the ellipsoidal correction to this metric is sub-millimetre.
                let gap = Self.geodesy.distance(from: here, to: point.coordinate)
                global.add(gap)
                if isOperational { operational.add(gap) }
                if gap > worstMetres {
                    worstMetres = gap
                    worstName = segment.name
                }
            }
        }

        print(
            """
            [Geo] interpolation vs geographiclib, \(Self.fixture.segments.count) segments:
              operational ≤\(Int(Self.operationalSegmentLengthNm)) nm  max=\
            \(operational.formattedMaxMetres) m  mean=\(operational.formattedMeanMetres) m \
            (\(operational.count) points)
              global                 max=\(global.formattedMaxMetres) m  mean=\
            \(global.formattedMeanMetres) m (worst: \(worstName))
            """
        )
        // Operational regime (100–500 nm legs, what the app actually interpolates)
        // is tight: only the ~f·s²/(8R) cross-track gap. The global bound absorbs
        // the transoceanic stress rows, where that gap grows as length² — the
        // documented sphere-vs-WGS84 modelling difference, not a bug.
        #expect(operational.maxAbsolute < Self.interpolationOperationalMaxM)
        #expect(operational.meanAbsolute < Self.interpolationOperationalMeanM)
        #expect(global.maxAbsolute < Self.interpolationGlobalMaxM)
    }

    // MARK: - Self-consistency (no reference data)

    @Test("Distance to interpolate(fraction:) is that fraction of the total")
    func interpolationIsArcLengthLinear() {
        // slerp advances at constant angular rate, so the distance from origin to
        // the fraction-f point must be exactly f of the total — independently of
        // the WGS84 reference. A lat/lon-interpolation bug violates this badly,
        // especially on the antimeridian and near-polar segments.
        var deviation = Deviations()  // metres
        let fractions = [0.1, 0.25, 0.5, 0.75, 0.9]
        for segment in Self.fixture.segments {
            let origin = segment.origin.coordinate
            let destination = segment.destination.coordinate
            let total = Self.geodesy.distance(from: origin, to: destination)
            for fraction in fractions {
                let here = Self.geodesy.interpolate(
                    from: origin, to: destination, fraction: fraction)
                let travelled = Self.geodesy.distance(from: origin, to: here)
                deviation.add(travelled - fraction * total)
            }
        }
        print(
            "[Geo] arc-length linearity: max=\(deviation.formattedMaxSci) m over "
                + "\(deviation.count) samples")
        #expect(deviation.maxAbsolute < Self.arcLengthConsistencyMaxM)
    }

    @Test("track(fraction: 1) equals the reversed initial bearing back from the destination")
    func finalTrackIsSelfConsistent() {
        // The forward azimuth at the destination equals the back-azimuth of the
        // reverse geodesic, i.e. initialBearing(destination→origin) + 180°. Both
        // are computed on the sphere, so they must agree to machine precision —
        // no reference involved. (The comparison against the WGS84 azi2 lives in
        // `bearingsMatchReference`.)
        var deviation = Deviations()  // degrees
        for segment in Self.fixture.segments {
            let origin = segment.origin.coordinate
            let destination = segment.destination.coordinate
            let finalTrack = Self.geodesy.track(from: origin, to: destination, fraction: 1.0)
            let reversed =
                Self.geodesy.initialBearing(from: destination, to: origin) + 180.0
            deviation.add(signedAngleDifference(finalTrack, reversed))
        }
        print("[Geo] final-track self-consistency: max=\(deviation.formattedMaxSci)°")
        #expect(deviation.maxAbsolute < Self.finalTrackConsistencyMaxDeg)
    }

    // MARK: - Targeted checks

    @Test("Geodetic→geocentric→geodetic latitude conversion is the identity")
    func latitudeConversionRoundTrips() {
        // Geocentric latitude is a private internal representation; converting a
        // geodetic latitude out and back must recover it to machine precision —
        // including the equator (identity) and the poles (degenerate, identity),
        // where the conversion's tan/atan could otherwise drift. A bias here would
        // silently displace every point the module places on the sphere.
        let latitudes = [
            -90.0, -89.9999, -66.5, -45.0, -23.5, -0.0001, 0.0, 0.0001, 23.5, 45.0,
            66.5, 89.9999, 90.0,
        ]
        var maxError = 0.0
        for latitude in latitudes {
            let geodeticRad = latitude * .pi / 180.0
            let roundTripped =
                SphericalGeodesy.geodeticLatitude(
                    fromGeocentric: SphericalGeodesy.geocentricLatitude(fromGeodetic: geodeticRad)
                ) * 180.0 / .pi
            #expect(roundTripped.isFinite)
            maxError = max(maxError, abs(roundTripped - latitude))
        }
        print("[Geo] latitude round-trip: max error=\(String(format: "%.3e", maxError))°")
        #expect(maxError < Self.latitudeRoundTripMaxDeg)
    }

    @Test("Interpolation returns the endpoints exactly at fraction 0 and 1")
    func interpolationEndpointsAreExact() {
        for segment in Self.fixture.segments {
            let origin = segment.origin.coordinate
            let destination = segment.destination.coordinate
            let atZero = Self.geodesy.interpolate(from: origin, to: destination, fraction: 0.0)
            let atOne = Self.geodesy.interpolate(from: origin, to: destination, fraction: 1.0)
            #expect(atZero.latitude == origin.latitude)
            #expect(atZero.longitude == origin.longitude)
            #expect(atOne.latitude == destination.latitude)
            #expect(atOne.longitude == destination.longitude)
        }
    }

    @Test("Interpolating across the antimeridian stays in range and never jumps")
    func antimeridianInterpolationIsContinuous() {
        // Nadi → Apia crosses +180°/−180°. lat/lon interpolation would either
        // swing the wrong way round the globe or emit out-of-range longitudes.
        let origin = Coordinate(latitude: -17.7554, longitude: 177.4434)
        let destination = Coordinate(latitude: -13.8300, longitude: -171.7513)
        let total = Self.geodesy.distance(from: origin, to: destination)
        let steps = 400

        var previous = origin
        var sawEast = false  // near +180
        var sawWest = false  // near −180
        var maxStepMetres = 0.0
        for step in 1...steps {
            let fraction = Double(step) / Double(steps)
            let here = Self.geodesy.interpolate(from: origin, to: destination, fraction: fraction)
            #expect(here.longitude >= -180.0 && here.longitude <= 180.0)
            #expect(here.latitude >= -90.0 && here.latitude <= 90.0)
            if here.longitude > 170.0 { sawEast = true }
            if here.longitude < -170.0 { sawWest = true }
            maxStepMetres = max(maxStepMetres, Self.geodesy.distance(from: previous, to: here))
            previous = here
        }
        // The path actually straddles the seam …
        #expect(sawEast && sawWest)
        // … yet every step is a small, continuous hop (no ~360° longitude jump),
        // proven in metres so the 0/360 seam cannot hide a discontinuity. A single
        // step is total/steps; allow a little slack.
        #expect(maxStepMetres < 3.0 * total / Double(steps))
    }

    @Test("Coincident endpoints yield finite results, no NaN and no divide-by-zero")
    func coincidentEndpointsAreFinite() {
        let point = Coordinate(latitude: 45.0, longitude: 45.0)
        #expect(Self.geodesy.distance(from: point, to: point) == 0.0)
        #expect(Self.geodesy.initialBearing(from: point, to: point).isFinite)
        for fraction in [0.0, 0.25, 0.5, 0.75, 1.0] {
            let track = Self.geodesy.track(from: point, to: point, fraction: fraction)
            let here = Self.geodesy.interpolate(from: point, to: point, fraction: fraction)
            #expect(track.isFinite)
            #expect(here.latitude.isFinite && here.longitude.isFinite)
            // Every point of a zero-length arc is the point itself.
            #expect(abs(here.latitude - point.latitude) < 1e-9)
            #expect(abs(here.longitude - point.longitude) < 1e-9)
        }
    }

    @Test("Near-antipodal and antipodal endpoints stay finite, never NaN")
    func antipodalEndpointsAreFinite() {
        // Near-antipodal (central angle just under π) exercises the slerp path;
        // exactly antipodal exercises the degenerate fallback. Both must stay
        // finite. The great circle is non-unique here, so the *values* are
        // unspecified by contract — only their finiteness is asserted. This is far
        // outside the operational domain (consecutive waypoints are never ~10 000
        // nm apart).
        let cases = [
            (
                Coordinate(latitude: 0.0, longitude: 0.0),
                Coordinate(latitude: 0.5, longitude: 179.5)
            ),
            (
                Coordinate(latitude: 0.0, longitude: 0.0),
                Coordinate(latitude: 0.0, longitude: 180.0)
            ),
            (
                Coordinate(latitude: 10.0, longitude: 20.0),
                Coordinate(latitude: -10.0, longitude: -160.0)
            ),
        ]
        for (origin, destination) in cases {
            #expect(Self.geodesy.distance(from: origin, to: destination).isFinite)
            #expect(Self.geodesy.initialBearing(from: origin, to: destination).isFinite)
            for fraction in [0.0, 0.25, 0.5, 0.75, 1.0] {
                let track = Self.geodesy.track(
                    from: origin, to: destination, fraction: fraction)
                let here = Self.geodesy.interpolate(
                    from: origin, to: destination, fraction: fraction)
                #expect(track.isFinite)
                #expect(here.latitude.isFinite && here.longitude.isFinite)
                #expect(here.latitude >= -90.0 && here.latitude <= 90.0)
                #expect(here.longitude >= -180.0 && here.longitude <= 180.0)
            }
        }
    }

    @Test("Initial bearing is continuous and in range across the 0/360 boundary")
    func bearingIsContinuousAcrossNorth() {
        // Sweep the destination through due north of a fixed origin: the bearing
        // passes 360 → 0 continuously. (Poles are avoided, so this isolates the
        // seam, not the polar singularity.)
        let origin = Coordinate(latitude: 0.0, longitude: 0.0)
        var previous = Self.geodesy.initialBearing(
            from: origin, to: Coordinate(latitude: 10.0, longitude: -5.0))
        var maxStep = 0.0
        var crossed = false
        var index = -50
        while index <= 50 {
            let longitude = Double(index) / 10.0  // −5.0 … +5.0
            let bearing = Self.geodesy.initialBearing(
                from: origin, to: Coordinate(latitude: 10.0, longitude: longitude))
            #expect(bearing >= 0.0 && bearing < 360.0)
            let step = abs(signedAngleDifference(bearing, previous))
            maxStep = max(maxStep, step)
            if (previous > 270.0 && bearing < 90.0) || (previous < 90.0 && bearing > 270.0) {
                crossed = true
            }
            previous = bearing
            index += 1
        }
        // Due north (lon 0) is exactly 0°, and neighbours straddle it.
        #expect(
            abs(
                signedAngleDifference(
                    Self.geodesy.initialBearing(
                        from: origin, to: Coordinate(latitude: 10.0, longitude: 0.0)),
                    0.0)) < 1e-9)
        #expect(crossed)  // a real 360→0 wrap occurs
        #expect(maxStep < 1.0)  // yet the wrap-aware step stays tiny
    }

    @Test("Track changes continuously along the arc and matches the initial bearing at fraction 0")
    func trackIsContinuousAndMatchesInitialBearing() {
        let origin = Coordinate(latitude: 51.4706, longitude: -0.4619)  // London
        let destination = Coordinate(latitude: 55.9736, longitude: 37.4125)  // Moscow

        // Equal by construction — initialBearing routes through track(…, 0).
        #expect(
            Self.geodesy.track(from: origin, to: destination, fraction: 0.0)
                == Self.geodesy.initialBearing(from: origin, to: destination))

        let steps = 500
        var previous = Self.geodesy.track(from: origin, to: destination, fraction: 0.0)
        var maxStep = 0.0
        for step in 1...steps {
            let fraction = Double(step) / Double(steps)
            let track = Self.geodesy.track(from: origin, to: destination, fraction: fraction)
            #expect(track >= 0.0 && track < 360.0)
            maxStep = max(maxStep, abs(signedAngleDifference(track, previous)))
            previous = track
        }
        // A great circle's track drifts smoothly; over 1/500 of the arc it moves a
        // fraction of a degree, nowhere near a discontinuity.
        #expect(maxStep < 1.0)
    }
}

// MARK: - Deviation bookkeeping

/// Smallest signed difference `a − b` for angles in degrees, wrapped to
/// `-180...180` so quantities near the 0/360 seam compare correctly.
private func signedAngleDifference(_ a: Double, _ b: Double) -> Double {
    var difference = (a - b).truncatingRemainder(dividingBy: 360.0)
    if difference > 180.0 {
        difference -= 360.0
    } else if difference < -180.0 {
        difference += 360.0
    }
    return difference
}

/// Running max-absolute, mean-signed and mean-absolute accumulator over a stream
/// of signed deviations.
private struct Deviations {
    private(set) var count = 0
    private(set) var maxAbsolute = 0.0
    private var sum = 0.0
    private var sumAbsolute = 0.0

    mutating func add(_ signed: Double) {
        count += 1
        sum += signed
        sumAbsolute += abs(signed)
        maxAbsolute = max(maxAbsolute, abs(signed))
    }

    var meanSigned: Double { count == 0 ? 0.0 : sum / Double(count) }
    var meanAbsolute: Double { count == 0 ? 0.0 : sumAbsolute / Double(count) }

    var formattedMax: String { String(format: "%.6f", maxAbsolute) }
    var formattedBias: String { String(format: "%+.6f", meanSigned) }
    var formattedMaxSci: String { String(format: "%.3e", maxAbsolute) }
    var formattedMaxMetres: String { String(format: "%.4f", maxAbsolute) }
    var formattedMeanMetres: String { String(format: "%.4f", meanAbsolute) }
    var formattedMaxPercent: String { String(format: "%.4f%%", maxAbsolute * 100.0) }
    var formattedBiasPercent: String { String(format: "%+.4f%%", meanSigned * 100.0) }
}
