import Foundation
import Testing

@testable import SunlineCore

@Suite("FlightPlan")
struct FlightPlanTests {
    private func waypoint(
        etaOffset: TimeInterval,
        flightLevel: Int
    ) -> Waypoint {
        Waypoint(
            coordinate: Coordinate(latitude: 0, longitude: 0),
            estimatedTimeOfArrival: Date(timeIntervalSince1970: etaOffset),
            flightLevel: flightLevel
        )
    }

    @Test("FL350 converts to 10 668 m")
    func flightLevelConvertsToMeters() {
        let cruise = waypoint(etaOffset: 0, flightLevel: 350)
        #expect(abs(cruise.altitudeInMeters - 10_668.0) < 0.0001)
    }

    @Test("Departure and arrival are the first and last waypoints")
    func endpointsAreFirstAndLast() {
        let first = waypoint(etaOffset: 0, flightLevel: 100)
        let last = waypoint(etaOffset: 3600, flightLevel: 350)
        let plan = FlightPlan(name: "TEST123", waypoints: [first, last])
        #expect(plan.departure == first)
        #expect(plan.arrival == last)
    }

    @Test("The text parser stub reports not-implemented")
    func parserStubThrowsNotImplemented() {
        #expect(throws: SunlineCoreError.notImplemented) {
            try TextFlightPlanParser().parse("EGLL 1200 FL350")
        }
    }
}
