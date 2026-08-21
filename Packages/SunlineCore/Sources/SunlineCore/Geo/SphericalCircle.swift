import Foundation

/// A small circle on the sphere: the locus of points a fixed angular distance from a
/// centre. Its one job here is to trace the day/night terminator — the circle of
/// radius `90° + depression` about the subsolar point — as coordinates a projection
/// can turn into a screen curve.
///
/// Latitude and longitude are treated as spherical angles, matching
/// ``OrthographicProjection`` and the `elevation = 90° − distance` identity the
/// terminator relies on (see ``SolarEphemeris/subsolarPoint(on:)``). This is plain
/// sphere geometry, not the ellipsoidal great-circle work in ``SphericalGeodesy``:
/// the two never mix, so the circle here uses geodetic latitude directly.
public enum SphericalCircle {
    /// `count` coordinates evenly spaced around the circle of angular radius
    /// `angularRadiusDegrees` about `center`, starting due north of it and proceeding
    /// clockwise (through east). Returns an empty array for `count <= 0`.
    ///
    /// Each point is the destination reached by travelling `angularRadiusDegrees`
    /// from `center` on the initial bearing `360°·i / count` (the spherical
    /// direct-geodesic formula), so every point is exactly that far from the centre.
    public static func points(
        around center: Coordinate,
        angularRadiusDegrees: Double,
        count: Int
    ) -> [Coordinate] {
        guard count > 0 else { return [] }

        let latitude = center.latitude * .pi / 180.0
        let longitude = center.longitude * .pi / 180.0
        let radius = angularRadiusDegrees * .pi / 180.0
        let sinLatitude = sin(latitude)
        let cosLatitude = cos(latitude)
        let sinRadius = sin(radius)
        let cosRadius = cos(radius)

        var result: [Coordinate] = []
        result.reserveCapacity(count)
        for index in 0..<count {
            let bearing = 2.0 * .pi * Double(index) / Double(count)
            let sinDestination =
                sinLatitude * cosRadius + cosLatitude * sinRadius * cos(bearing)
            let destinationLatitude = asin(min(1.0, max(-1.0, sinDestination)))
            let destinationLongitude =
                longitude
                + atan2(
                    sin(bearing) * sinRadius * cosLatitude,
                    cosRadius - sinLatitude * sinDestination
                )
            result.append(
                Coordinate(
                    latitude: destinationLatitude * 180.0 / .pi,
                    longitude: wrapLongitude(destinationLongitude * 180.0 / .pi)
                )
            )
        }
        return result
    }

    /// Wrap a longitude in degrees into `-180...180`.
    private static func wrapLongitude(_ value: Double) -> Double {
        let wrapped = (value + 540.0).truncatingRemainder(dividingBy: 360.0)
        return (wrapped < 0 ? wrapped + 360.0 : wrapped) - 180.0
    }
}
