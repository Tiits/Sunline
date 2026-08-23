import Foundation
import Testing

@testable import SunlineCore

/// Binding stored observations to a recomputed report. This is what lets the takeoff be
/// re-anchored after a departure slip without orphaning the calibration data: an exact
/// id match when the anchor is unchanged, a same-kind rebind when it moved, and — never a
/// silent drop — an explicit "unmatched" when the crossing is gone.
@Suite("ObservationMatcher")
struct ObservationMatcherTests {

    // MARK: - Helpers

    /// A minimal determined event; only id, kind, and time matter to the matcher.
    private static func event(_ id: UUID, _ kind: SolarEventKind, at time: Date) -> SolarEvent {
        SolarEvent(
            id: id,
            kind: kind,
            timing: .determined(time: time, worstCaseSeconds: 10),
            coordinate: Coordinate(latitude: 0, longitude: 0),
            altitudeInMeters: 10_000,
            solarAzimuth: 90,
            trackDegrees: 90,
            relativeBearing: 0,
            discCrossingSeconds: 100,
            uncertainty: EventUncertainty(
                depressionModelHalfWidthDegrees: 0.1,
                solarFloorDegrees: 0.01,
                positionGapDegrees: 0,
                totalElevationDegrees: 0.11,
                crossingRateDegreesPerSecond: 0.005,
                dominantSource: .depressionModel),
            isReliable: true)
    }

    private static func observation(
        kind: ObservationKind, eventID: UUID?, observed: Date, computed: Date?
    ) -> FlightObservation {
        FlightObservation(
            kind: kind, observedTime: observed, eventID: eventID, computedTime: computed,
            recordedAt: observed)
    }

    private static let t0 = Date(timeIntervalSinceReferenceDate: 800_000_000)

    // MARK: - Exact

    @Test("An unchanged anchor binds every observation by exact id")
    func exactMatch() {
        let id = UUID()
        let events = [Self.event(id, .sunrise, at: Self.t0)]
        let obs = Self.observation(
            kind: .sunrise, eventID: id, observed: Self.t0.addingTimeInterval(60), computed: Self.t0
        )

        let resolved = ObservationMatcher.resolve([obs], against: events)
        #expect(resolved.count == 1)
        #expect(resolved.first?.binding == .exact)
        #expect(resolved.first?.eventID == id)
    }

    // MARK: - Rebind (the re-anchor case)

    @Test("A moved anchor rebinds to the nearest same-kind event")
    func rebindAfterReanchor() throws {
        // Recorded against a sunrise at t0…
        let oldID = UUID()
        let obs = Self.observation(
            kind: .sunrise, eventID: oldID, observed: Self.t0.addingTimeInterval(90),
            computed: Self.t0)
        // …but the recomputed report has a different sunrise (new id, +25 min) and a sunset.
        let newSunrise = UUID()
        let events = [
            Self.event(newSunrise, .sunrise, at: Self.t0.addingTimeInterval(1500)),
            Self.event(UUID(), .sunset, at: Self.t0.addingTimeInterval(40_000)),
        ]

        let resolved = try #require(ObservationMatcher.resolve([obs], against: events).first)
        #expect(resolved.binding == .rebound)
        #expect(resolved.eventID == newSunrise)  // the sunset is never a candidate
    }

    @Test("Rebind after a real LX19 re-anchor keeps the observation and moves the delta")
    func rebindAcrossRealReanchor() throws {
        let saved = try SavedFlightTests.lx19SavedFlight()
        let event = try #require(saved.report.events.first)
        let computed = try #require(event.time)
        let obs = Self.observation(
            kind: ObservationKind(event.kind), eventID: event.id,
            observed: computed.addingTimeInterval(60), computed: computed)

        // Slip the departure by 20 minutes and recompute.
        let moved = saved.plan.reAnchored(to: saved.plan.anchor.addingTimeInterval(20 * 60))
        let movedReport = SolarEventFinder().report(for: moved)
        let movedEvent = try #require(movedReport.events.first { $0.kind == event.kind })
        #expect(movedEvent.id != event.id)  // the id moved with the anchor

        let resolved = try #require(
            ObservationMatcher.resolve([obs], against: movedReport.events).first)
        #expect(resolved.binding == .rebound)
        #expect(resolved.eventID == movedEvent.id)

        // The observed time is unchanged; the delta simply recomputes against the new time.
        let newDelta = obs.observedTime.timeIntervalSince(try #require(movedEvent.time))
        let oldDelta = obs.observedTime.timeIntervalSince(computed)
        #expect(newDelta != oldDelta)
    }

    // MARK: - Unmatched (kept, not dropped)

    @Test("An observation whose kind has no event is kept as unmatched")
    func unmatchedWhenKindAbsent() throws {
        let events = [Self.event(UUID(), .sunrise, at: Self.t0)]
        let sunset = Self.observation(
            kind: .sunset, eventID: UUID(), observed: Self.t0, computed: nil)

        let resolved = try #require(ObservationMatcher.resolve([sunset], against: events).first)
        #expect(resolved.binding == .unmatched)
        #expect(resolved.eventID == nil)
    }

    // MARK: - Uniqueness (no silent hiding)

    @Test("Two observations never collapse onto one event; the loser stays unmatched")
    func eachEventClaimedOnce() {
        // Two sunrise observations, but only one sunrise remains after a re-anchor.
        let onlySunrise = UUID()
        let events = [Self.event(onlySunrise, .sunrise, at: Self.t0.addingTimeInterval(1500))]
        let first = Self.observation(
            kind: .sunrise, eventID: UUID(), observed: Self.t0, computed: Self.t0)
        let second = Self.observation(
            kind: .sunrise, eventID: UUID(), observed: Self.t0.addingTimeInterval(300),
            computed: Self.t0.addingTimeInterval(300))

        let resolved = ObservationMatcher.resolve([first, second], against: events)
        #expect(resolved.count == 2)
        let bound = resolved.filter { $0.eventID == onlySunrise }
        #expect(bound.count == 1)  // exactly one claims the event
        #expect(resolved.contains { $0.binding == .unmatched })  // the other is kept, unmatched
    }
}
