import Foundation
import Testing

@testable import SunlineCore

@Suite("Solar")
struct SolarTests {
    @Test("There are exactly two kinds of solar event")
    func kindsAreSunriseAndSunset() {
        #expect(SolarEventKind.allCases == [.sunrise, .sunset])
    }

    @Test("SunPosition stores altitude and azimuth")
    func sunPositionStoresComponents() {
        let position = SunPosition(altitude: -0.83, azimuth: 270)
        #expect(position.altitude == -0.83)
        #expect(position.azimuth == 270)
    }

    @Test("A determined event exposes its interval, midpoint and payload")
    func determinedEventExposesInterval() {
        let midpoint = Date(timeIntervalSince1970: 1_000)
        let event = SolarEvent(
            kind: .sunrise,
            timing: .determined(time: midpoint, worstCaseSeconds: 60),
            coordinate: Coordinate(latitude: 50, longitude: -30),
            altitudeInMeters: 11_887.2,
            solarAzimuth: 80,
            trackDegrees: 90,
            relativeBearing: 350,
            discCrossingSeconds: 200,
            uncertainty: EventUncertainty(
                depressionModelHalfWidthDegrees: 0.15,
                solarFloorDegrees: 0.016,
                positionGapDegrees: 0,
                totalElevationDegrees: 0.166,
                crossingRateDegreesPerSecond: 0.0028,
                dominantSource: .depressionModel),
            isReliable: true)
        #expect(event.kind == .sunrise)
        #expect(event.time == midpoint)
        #expect(event.worstCaseSeconds == 60)
        #expect(event.earliest == midpoint.addingTimeInterval(-60))
        #expect(event.latest == midpoint.addingTimeInterval(60))
        #expect(event.relativeBearing == 350)
        #expect(event.isReliable)
        #expect(event.reliabilityCause == nil)
    }

    @Test("An indeterminable event has no time but keeps its payload")
    func indeterminableEventHasNoTime() {
        let event = SolarEvent(
            kind: .sunset,
            timing: .indeterminable,
            coordinate: Coordinate(latitude: 78, longitude: 0),
            altitudeInMeters: 11_887.2,
            solarAzimuth: 0,
            trackDegrees: 270,
            relativeBearing: 90,
            discCrossingSeconds: 5_400,
            uncertainty: EventUncertainty(
                depressionModelHalfWidthDegrees: 0.15,
                solarFloorDegrees: 0.016,
                positionGapDegrees: 0,
                totalElevationDegrees: 0.166,
                crossingRateDegreesPerSecond: 5e-5,
                dominantSource: .depressionModel),
            isReliable: false,
            reliabilityCause: .grazingGeometry)
        #expect(event.time == nil)
        #expect(event.worstCaseSeconds == nil)
        #expect(event.earliest == nil)
        #expect(event.discCrossingSeconds == 5_400)
        #expect(event.reliabilityCause == .grazingGeometry)
    }
}
