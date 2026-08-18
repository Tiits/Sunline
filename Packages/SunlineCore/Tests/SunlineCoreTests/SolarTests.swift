import Foundation
import Testing

@testable import SunlineCore

@Suite("Solar")
struct SolarTests {
    @Test("There are exactly two kinds of solar event")
    func kindsAreSunriseAndSunset() {
        #expect(SolarEventKind.allCases == [.sunrise, .sunset])
    }

    @Test("SolarEvent retains its payload")
    func eventRetainsPayload() {
        let event = SolarEvent(
            kind: .sunrise,
            time: Date(timeIntervalSince1970: 0),
            coordinate: Coordinate(latitude: 0, longitude: 0),
            relativeBearing: 90
        )
        #expect(event.kind == .sunrise)
        #expect(event.relativeBearing == 90)
    }

    @Test("SunPosition stores altitude and azimuth")
    func sunPositionStoresComponents() {
        let position = SunPosition(altitude: -0.83, azimuth: 270)
        #expect(position.altitude == -0.83)
        #expect(position.azimuth == 270)
    }
}
