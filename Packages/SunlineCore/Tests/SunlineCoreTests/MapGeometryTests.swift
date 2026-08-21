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
}
