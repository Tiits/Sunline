import Foundation
import Testing

@testable import SunlineCore

/// Geometry the route map is built on: the orthographic projection and the spherical
/// small circle that traces the terminator. Both are pure geometry, so they are tested
/// here rather than only exercised through the view.
@Suite("Map geometry")
struct MapGeometryTests {

    /// Angular distance between two coordinates, in degrees, via an independent
    /// haversine — deliberately not the projection's own maths, so it is a real check.
    private static func angularDistanceDegrees(_ a: Coordinate, _ b: Coordinate) -> Double {
        let lat1 = a.latitude * .pi / 180.0
        let lat2 = b.latitude * .pi / 180.0
        let dLat = (b.latitude - a.latitude) * .pi / 180.0
        let dLon = (b.longitude - a.longitude) * .pi / 180.0
        let h =
            sin(dLat / 2) * sin(dLat / 2)
            + cos(lat1) * cos(lat2) * sin(dLon / 2) * sin(dLon / 2)
        return 2 * atan2(h.squareRoot(), (1 - h).squareRoot()) * 180.0 / .pi
    }

    // MARK: - Orthographic projection

    @Test("The projection centre maps to the disc origin")
    func centreMapsToOrigin() throws {
        for center in [
            Coordinate(latitude: 0, longitude: 0),
            Coordinate(latitude: 51.5, longitude: -25),
            Coordinate(latitude: -33.9, longitude: 151.2),
            Coordinate(latitude: 89, longitude: 170),
        ] {
            let projection = OrthographicProjection(center: center)
            let origin = try #require(projection.project(center))
            #expect(abs(origin.x) < 1e-12)
            #expect(abs(origin.y) < 1e-12)
        }
    }

    @Test("A point 90° away maps to the rim")
    func ninetyDegreesMapsToTheRim() throws {
        // From an equatorial centre the cardinal points 90° away land on the axes.
        let equator = OrthographicProjection(center: Coordinate(latitude: 0, longitude: 0))
        let east = try #require(equator.project(Coordinate(latitude: 0, longitude: 90)))
        let west = try #require(equator.project(Coordinate(latitude: 0, longitude: -90)))
        let north = try #require(equator.project(Coordinate(latitude: 90, longitude: 0)))
        #expect(abs(east.x - 1) < 1e-12 && abs(east.y) < 1e-12)
        #expect(abs(west.x + 1) < 1e-12 && abs(west.y) < 1e-12)
        #expect(abs(north.x) < 1e-12 && abs(north.y - 1) < 1e-12)

        // For an off-equator centre, every point exactly 90° away still lands on the
        // rim, and the projected radius is the sine of the angular distance in general.
        let center = Coordinate(latitude: 40, longitude: 130)
        let projection = OrthographicProjection(center: center)
        for point in SphericalCircle.points(around: center, angularRadiusDegrees: 90, count: 24) {
            let projected = try #require(projection.project(point))
            #expect(abs(projected.radius - 1) < 1e-9)
        }
    }

    @Test("Projected radius equals the sine of the angular distance on the near side")
    func radiusIsSineOfAngularDistance() throws {
        let center = Coordinate(latitude: 30, longitude: -20)
        let projection = OrthographicProjection(center: center)
        var worst = 0.0
        for radius in stride(from: 5.0, through: 85.0, by: 10.0) {
            for point in SphericalCircle.points(
                around: center, angularRadiusDegrees: radius, count: 16)
            {
                let projected = try #require(projection.project(point))
                worst = max(worst, abs(projected.radius - sin(radius * .pi / 180.0)))
            }
        }
        print("[MapGeometry] orthographic radius vs sin(distance): worst = \(worst)")
        #expect(worst < 1e-12)
    }

    @Test("The far hemisphere is culled")
    func farHemisphereIsCulled() {
        let center = Coordinate(latitude: 20, longitude: 10)
        let projection = OrthographicProjection(center: center)

        // The antipode and anything past 90° are on the far side: no projection.
        let antipode = Coordinate(latitude: -20, longitude: -170)
        #expect(projection.project(antipode) == nil)
        for radius in [90.001, 100.0, 135.0, 179.0] {
            for point in SphericalCircle.points(
                around: center, angularRadiusDegrees: radius, count: 12)
            {
                #expect(projection.project(point) == nil)
            }
        }
        // …while the near side (just inside 90°) always projects.
        for point in SphericalCircle.points(
            around: center, angularRadiusDegrees: 89.9, count: 12)
        {
            #expect(projection.project(point) != nil)
        }
    }

    // MARK: - Spherical small circle

    @Test("Every point of a spherical circle is its angular radius from the centre")
    func circlePointsAreEquidistant() {
        let center = Coordinate(latitude: 62, longitude: -14)
        for radius in [1.0, 30.0, 90.0, 120.0] {
            let points = SphericalCircle.points(
                around: center, angularRadiusDegrees: radius, count: 90)
            #expect(points.count == 90)
            var worst = 0.0
            for point in points {
                worst = max(worst, abs(Self.angularDistanceDegrees(center, point) - radius))
            }
            #expect(worst < 1e-9)
        }
        #expect(SphericalCircle.points(around: center, angularRadiusDegrees: 45, count: 0).isEmpty)
    }

    // MARK: - Hemisphere clip (shared by land fill and the terminator)

    /// The maximum length, in disc radii, a single rendered segment may span. Measured
    /// real coastline steps (110 m Natural Earth, ~1 km quantised) project to at most
    /// ~0.063 radii even at the unfavourable polar centre, and the rim-closure bridges
    /// are resampled to ≤0.03; a spurious chord that closes a straddling ring across the
    /// disc instead of along the limb spans on the order of a diameter (~1–2 radii). This
    /// bound sits a comfortable ~1.5× above true geometry and ~15× below any chord, so it
    /// passes real coastline yet fails the band bug outright.
    private static let maxSegmentRadii = 0.10

    /// Centres chosen to exercise the awkward cases the clip must survive: the route's
    /// own mid-Atlantic centre, a polar centre (rings wrap the pole), and a centre on the
    /// antimeridian (rings straddle the ±180° seam).
    private static let clipCentres: [(name: String, coordinate: Coordinate)] = [
        (
            "route mid-Atlantic",
            SphericalGeodesy().interpolate(
                from: Coordinate(latitude: 40.6917, longitude: -74.1683),
                to: Coordinate(latitude: 47.4647, longitude: 8.5492), fraction: 0.5)
        ),
        ("Atlantic", Coordinate(latitude: 45, longitude: -30)),
        ("polar", Coordinate(latitude: 89, longitude: 0)),
        ("antimeridian", Coordinate(latitude: 0, longitude: 180)),
    ]

    @Test("Clipped land rings render only short segments — never a chord across the disc")
    func clippedRingsHaveNoChords() throws {
        let land = try Self.loadLandRings()
        #expect(land.count > 100)  // the shipped 110 m set, not an empty decode

        var worstOverall = 0.0
        var worstCentre = ""
        for (name, centre) in Self.clipCentres {
            let projection = OrthographicProjection(center: centre)
            var maxSegment = 0.0
            var totalSegment = 0.0
            var segmentCount = 0
            var maxRadius = 0.0
            for ring in land {
                for polygon in projection.clippedToVisibleHemisphere(ring) {
                    #expect(polygon.count >= 3)
                    for index in polygon.indices {
                        let a = polygon[index]
                        let b = polygon[(index + 1) % polygon.count]  // closed: last→first too
                        let length = ((a.x - b.x) * (a.x - b.x) + (a.y - b.y) * (a.y - b.y))
                            .squareRoot()
                        maxSegment = max(maxSegment, length)
                        totalSegment += length
                        segmentCount += 1
                        maxRadius = max(maxRadius, a.radius)
                    }
                }
            }
            let meanSegment = segmentCount == 0 ? 0 : totalSegment / Double(segmentCount)
            print(
                "[MapGeometry] clip @ \(name): max segment=\(String(format: "%.4f", maxSegment)) "
                    + "mean=\(String(format: "%.4f", meanSegment)) radii, "
                    + "max radius=\(String(format: "%.6f", maxRadius)) over \(segmentCount) segments"
            )
            // The guard rail: no chord. And the mean stays tiny — a single spurious chord
            // among thousands of real steps would lift the mean off its ~0.01 floor.
            #expect(maxSegment < Self.maxSegmentRadii)
            #expect(meanSegment < 0.02)
            // Nothing escapes the disc (rim points sit at radius 1 to rounding).
            #expect(maxRadius < 1 + 1e-9)
            if maxSegment > worstOverall {
                worstOverall = maxSegment
                worstCentre = name
            }
        }
        print(
            "[MapGeometry] clip worst segment overall: \(String(format: "%.4f", worstOverall)) "
                + "radii at \(worstCentre) (bound \(Self.maxSegmentRadii))")
    }

    @Test("Landmarks project to their expected places relative to the disc centre")
    func landmarksProjectCorrectly() throws {
        let departure = Coordinate(latitude: 40.6917, longitude: -74.1683)  // KEWR
        let arrival = Coordinate(latitude: 47.4647, longitude: 8.5492)  // LSZH
        let centre = SphericalGeodesy().interpolate(from: departure, to: arrival, fraction: 0.5)
        let projection = OrthographicProjection(center: centre)

        // The centre maps to the origin, by definition.
        let origin = try #require(projection.project(centre))
        #expect(origin.radius < 1e-9)

        let ewr = try #require(projection.project(departure))
        let zrh = try #require(projection.project(arrival))
        // KEWR is the western endpoint, LSZH the eastern: opposite sides of the meridian
        // through the centre.
        #expect(ewr.x < 0)
        #expect(zrh.x > 0)
        // The centre is their great-circle midpoint, so the route is a diameter of the
        // disc: KEWR and LSZH are equidistant from the origin (equal radii, to the
        // sphere-vs-ellipsoid hair) and sit at opposite ends of that diameter — the
        // projection maps a great circle through the centre to a straight line, so
        // KEWR ≈ −LSZH.
        #expect(abs(ewr.radius - zrh.radius) < 0.01)
        #expect(abs(ewr.x + zrh.x) < 0.01)
        #expect(abs(ewr.y + zrh.y) < 0.01)

        // The North Pole lies due north of any centre: it projects onto the +y axis
        // (x exactly 0), at a height equal to the cosine of the centre's latitude.
        let pole = try #require(projection.project(Coordinate(latitude: 90, longitude: 0)))
        #expect(abs(pole.x) < 1e-9)
        #expect(pole.y > 0)
        #expect(abs(pole.y - cos(centre.latitude * .pi / 180)) < 1e-9)

        // A point on the centre's own meridian, down at the equator, is due south: on the
        // −y axis, at radius sin(centre latitude) since it is exactly that far away.
        let southEquator = try #require(
            projection.project(Coordinate(latitude: 0, longitude: centre.longitude)))
        #expect(abs(southEquator.x) < 1e-9)
        #expect(southEquator.y < 0)
        #expect(abs(southEquator.radius - sin(centre.latitude * .pi / 180)) < 1e-9)

        // Sydney is on the far hemisphere from the north Atlantic — culled entirely.
        #expect(projection.project(Coordinate(latitude: -33.9, longitude: 151.2)) == nil)
    }

    @Test("A straddling cap clips to exactly its own side of the limb — the terminator's day cap")
    func clipEnclosesTheCapSide() throws {
        // A cap centred just inside the eastern limb: part of its boundary circle is on
        // the far hemisphere, so the ring straddles the limb and must be closed along it.
        // This is exactly the terminator's day cap in miniature — the near-pole side.
        let centre = Coordinate(latitude: 0, longitude: 0)
        let projection = OrthographicProjection(center: centre)
        let capCentre = Coordinate(latitude: 0, longitude: 70)
        let capRadius = 40.0
        let ring = SphericalCircle.points(
            around: capCentre, angularRadiusDegrees: capRadius, count: 180)

        let inside = projection.clippedToVisibleHemisphere(ring)
        #expect(inside.count == 1)  // a small circle meets the limb great circle at most twice
        let capPolygon = try #require(inside.first)

        // Every visible probe, tagged with whether it is truly inside the cap (within
        // capRadius of capCentre): the clipped polygon must agree exactly. This pins the
        // side — the region that must be filled is the cap's own side of the limb, not the
        // whole disc (the band bug's failure mode) and not the complement.
        var checked = 0
        for latitude in stride(from: -80.0, through: 80.0, by: 10.0) {
            for longitude in stride(from: -80.0, through: 160.0, by: 10.0) {
                let probe = Coordinate(latitude: latitude, longitude: longitude)
                guard let projected = projection.project(probe) else { continue }
                // Skip probes within ~2° of the boundary circle (inside/outside genuinely
                // ambiguous there) and those on the rim itself, which lie on the polygon's
                // own limb edge where a ray cast is undecidable.
                let distance = Self.angularDistanceDegrees(capCentre, probe)
                if abs(distance - capRadius) < 2 || projected.radius > 0.99 { continue }
                checked += 1
                #expect(
                    Self.polygonContains(capPolygon, projected) == (distance < capRadius),
                    "probe \(probe): dist=\(distance)")
            }
        }
        #expect(checked > 100)  // a real sweep, not a couple of lucky points
    }

    @Test("A ring wholly on the near side is returned whole; wholly on the far side, not at all")
    func clipHandlesWhollyVisibleAndWhollyCulled() {
        let projection = OrthographicProjection(center: Coordinate(latitude: 0, longitude: 0))

        // A small cap near the centre never reaches the limb: one polygon, no rim arc,
        // every vertex strictly inside the disc.
        let near = SphericalCircle.points(
            around: Coordinate(latitude: 0, longitude: 0), angularRadiusDegrees: 20, count: 60)
        let nearClipped = projection.clippedToVisibleHemisphere(near)
        #expect(nearClipped.count == 1)
        #expect(nearClipped.first?.allSatisfy { $0.radius < 1 } == true)

        // A small cap around the antipode is wholly on the far hemisphere: nothing.
        let far = SphericalCircle.points(
            around: Coordinate(latitude: 0, longitude: 180), angularRadiusDegrees: 20, count: 60)
        #expect(projection.clippedToVisibleHemisphere(far).isEmpty)
        #expect(projection.visibleArcs(of: far).isEmpty)
    }

    @Test("Clipped land encloses land and excludes ocean, even where continents wrap the limb")
    func clippedLandFillsLandNotOcean() throws {
        let land = try Self.loadLandRings()
        // Probe points well clear of coastlines (so quantised outlines don't make the call
        // ambiguous), grouped by a projection centre they are all visible from. The
        // centres are chosen for the awkward cases: the Atlantic centre puts Japan almost
        // wholly over the far limb (a tiny visible sliver), the Mediterranean centre does
        // the same to North America, and both have Eurasia crossing the limb six times —
        // so the multi-gap weave and the mostly-culled ring are exercised, not just the
        // tidy single-gap case. The antimeridian centre pins the intrinsic-orientation
        // read across the ±180° seam.
        let cases: [(centre: Coordinate, probes: [(String, Coordinate, Bool)])] = [
            (
                Coordinate(latitude: 52, longitude: -35),
                [
                    ("Kansas", Coordinate(latitude: 39, longitude: -98), true),
                    ("central Europe", Coordinate(latitude: 49, longitude: 15), true),
                    ("Sahara", Coordinate(latitude: 24, longitude: 12), true),
                    ("mid-Atlantic", Coordinate(latitude: 35, longitude: -45), false),
                    ("North Sea", Coordinate(latitude: 56, longitude: 3), false),
                ]
            ),
            (
                Coordinate(latitude: 30, longitude: 5),
                [
                    ("central Europe", Coordinate(latitude: 49, longitude: 15), true),
                    ("Sahara", Coordinate(latitude: 24, longitude: 12), true),
                    ("Arabia", Coordinate(latitude: 24, longitude: 45), true),
                    ("mid-Atlantic", Coordinate(latitude: 35, longitude: -45), false),
                    ("Gulf of Guinea", Coordinate(latitude: 0, longitude: 0), false),
                ]
            ),
            (
                Coordinate(latitude: 0, longitude: 180),
                [
                    ("New Guinea", Coordinate(latitude: -5, longitude: 141), true),
                    ("Borneo", Coordinate(latitude: 0, longitude: 114), true),
                    ("Australia", Coordinate(latitude: -25, longitude: 133), true),
                    ("central Pacific", Coordinate(latitude: 0, longitude: 180), false),
                    ("east Pacific", Coordinate(latitude: 0, longitude: -150), false),
                ]
            ),
        ]
        for (centre, probes) in cases {
            let projection = OrthographicProjection(center: centre)
            let polygons = land.flatMap { projection.clippedToVisibleHemisphere($0) }
            for (name, coordinate, isLand) in probes {
                let point = try #require(projection.project(coordinate))
                // Land is filled under the non-zero rule; with consistently wound rings
                // (outer one way, lakes the other) an even–odd crossing count has the same
                // parity, so an odd count means "inside the land".
                let crossings = polygons.reduce(0) {
                    $0 + (Self.polygonContains($1, point) ? 1 : 0)
                }
                #expect(
                    (crossings % 2 == 1) == isLand,
                    "\(name) from \(centre): crossings=\(crossings), expected land=\(isLand)")
            }
        }
    }

    // MARK: - Clip test helpers

    /// Even–odd ray cast: is `point` inside the closed `polygon`?
    private static func polygonContains(_ polygon: [ProjectedPoint], _ point: ProjectedPoint)
        -> Bool
    {
        var inside = false
        var j = polygon.count - 1
        for i in polygon.indices {
            let a = polygon[i]
            let b = polygon[j]
            if (a.y > point.y) != (b.y > point.y) {
                let t = (point.y - a.y) / (b.y - a.y)
                if point.x < a.x + t * (b.x - a.x) { inside.toggle() }
            }
            j = i
        }
        return inside
    }

    /// Decode the shipped compact land resource (flat `[lon, lat]` integers in units of
    /// `1/scale` degree) into coordinate rings — the same bytes the app bundles, so the
    /// invariant runs over the real geometry.
    private static func loadLandRings() throws -> [[Coordinate]] {
        let url = try #require(
            Bundle.module.url(
                forResource: "land_110m", withExtension: "json", subdirectory: "Fixtures")
                ?? Bundle.module.url(forResource: "land_110m", withExtension: "json"))
        struct RawLand: Decodable {
            struct Meta: Decodable { let scale: Double }
            let metadata: Meta
            let rings: [[Int]]
        }
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        let raw = try decoder.decode(RawLand.self, from: try Data(contentsOf: url))
        let scale = raw.metadata.scale
        return raw.rings.map { flat in
            stride(from: 0, to: flat.count - 1, by: 2).map { index in
                Coordinate(
                    latitude: Double(flat[index + 1]) / scale,
                    longitude: Double(flat[index]) / scale)
            }
        }
    }
}
