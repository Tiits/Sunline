import Testing

@testable import SunlineCore

@Suite("Geo")
struct GeoTests {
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
}
