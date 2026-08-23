import Foundation
import Testing

@testable import SunlineCore

/// The saved-flight record format — the persistence contract for the calibration
/// dataset. These tests defend two properties the format lives or dies by:
///
/// - **Compatibility.** A committed v1 record (`saved_flight_v1.json`) still decodes,
///   and an unknown version is rejected loudly. The fixture is a *frozen literal*: it
///   is committed as bytes and only ever decoded here, never re-encoded — a fixture the
///   code rewrites could not fail when the format drifts, which is its whole purpose.
/// - **Deterministic reload.** The report recomputed from a decoded plan re-encodes to
///   the exact bytes stored at save time — nothing upstream carries hidden per-run state.
@Suite("SavedFlight")
struct SavedFlightTests {

    // MARK: - Pipeline (mirrors the OFP reconciliation tests)

    private static func fixtureURL(_ name: String, _ ext: String) -> URL {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: name, withExtension: ext)
            ?? { fatalError("\(name).\(ext) not found in test bundle") }()
    }

    /// Build the LX19 saved flight end-to-end from the positioned-text fixture, exactly
    /// as a real import would, with a fixed id and save time so the record is stable.
    static func lx19SavedFlight() throws -> SavedFlight {
        let url = fixtureURL("lx19_ofp.postext", "json")
        let positioned = try JSONDecoder().decode(
            PositionedDocument.self, from: try Data(contentsOf: url))
        let raw = try OFPParser.parse(positioned)
        let reconciled = try OFPReconciler().reconcile(raw, resolver: BundledAirportTable())

        let candidates = OFPFlightPlanBuilder.suggestedTakeoffs(from: reconciled.header)
        let takeoff = try #require(candidates.first { $0.base == .scheduled }).takeoff
        let name = reconciled.header.flightNumber ?? "LX19"
        let plan = try OFPFlightPlanBuilder.deadReckonedFlightPlan(
            from: reconciled, takeoff: takeoff, name: name
        ).plan
        let report = SolarEventFinder().report(for: plan)

        var savedAtComponents = DateComponents()
        savedAtComponents.year = 2026
        savedAtComponents.month = 8
        savedAtComponents.day = 18
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let savedAt = utc.date(from: savedAtComponents)!  // 2026-08-18T00:00:00Z

        return SavedFlight(
            id: UUID(uuidString: "00000000-0000-0000-0000-0000000000A1")!,
            savedAt: savedAt,
            plan: plan,
            takeoffSource: .scheduled,
            candidateTakeoffs: candidates,
            source: FlightPlanSource(header: reconciled.header, sourceFilename: "LX19_OFP.pdf"),
            report: report,
            observations: []
        )
    }

    // MARK: - Compatibility (the frozen v1 fixture)

    @Test("A committed v1 record still decodes, field for field")
    func decodesCommittedV1Fixture() throws {
        let url = Self.fixtureURL("saved_flight_v1", "json")
        let saved = try SavedFlight.makeDecoder().decode(
            SavedFlight.self, from: try Data(contentsOf: url))

        #expect(saved.schemaVersion == 1)
        #expect(saved.takeoffSource == .scheduled)
        #expect(saved.observations.isEmpty)

        // The curated source whitelist — identity, no registration.
        #expect(saved.source?.flightNumber == "LX19")
        #expect(saved.source?.originICAO == "KEWR")
        #expect(saved.source?.destinationICAO == "LSZH")
        #expect(saved.source?.ofpRelease == "RLS 6 / 18Aug26 01.33Z")
        #expect(saved.source?.sourceFilename == "LX19_OFP.pdf")

        // All three OFP time bases survived as evidence.
        #expect(saved.candidateTakeoffs.map(\.base) == [.scheduled, .estimated, .atc])

        // The plan and its one dawn.
        #expect(saved.plan.name == "LX19")
        #expect(saved.plan.waypoints.count == 37)
        #expect(saved.report.events.count == 1)
        let event = try #require(saved.report.events.first)
        #expect(event.kind == .sunrise)
        #expect(event.time != nil)
    }

    @Test("An unknown schema version is rejected loudly, never half-read")
    func rejectsUnknownSchemaVersion() throws {
        let url = Self.fixtureURL("saved_flight_v1", "json")
        let raw = try String(contentsOf: url, encoding: .utf8)
        // Bump only the version field; everything else stays a valid v1 body.
        let bumped = raw.replacingOccurrences(
            of: "\"schemaVersion\" : 1", with: "\"schemaVersion\" : 2")
        #expect(bumped != raw)  // guard against the pretty-print spacing drifting

        #expect(throws: SavedFlightError.unsupportedSchemaVersion(found: 2, supported: 1)) {
            _ = try SavedFlight.makeDecoder().decode(
                SavedFlight.self, from: Data(bumped.utf8))
        }
    }

    // MARK: - Deterministic reload

    @Test("The report recomputed from a reloaded plan is byte-identical to the stored one")
    func reloadReportIsByteIdentical() throws {
        let saved = try Self.lx19SavedFlight()

        // Save → reload.
        let data = try SavedFlight.makeEncoder().encode(saved)
        let reloaded = try SavedFlight.makeDecoder().decode(SavedFlight.self, from: data)

        // Recompute from the reloaded plan, as the detail screen does.
        let recomputed = SolarEventFinder().report(for: reloaded.plan)

        // Compare at the byte level: the stored report and a fresh recompute must encode
        // identically. In-memory Doubles differ below the millisecond the ISO-8601
        // encoding keeps, but both sides round the same deterministic value the same way,
        // so the bytes match — the property that keeps observations bound to their events.
        let encoder = SavedFlight.makeEncoder()
        let storedReportBytes = try encoder.encode(reloaded.report)
        let recomputedReportBytes = try encoder.encode(recomputed)
        let identical = storedReportBytes == recomputedReportBytes
        print(
            "[SavedFlight] recomputed report byte-identical to stored on reload: \(identical) "
                + "(\(storedReportBytes.count) bytes)")
        #expect(identical)

        // And the event ids specifically survive the round trip unchanged.
        #expect(reloaded.report.events.map(\.id) == recomputed.events.map(\.id))
    }

    @Test("Encoding is stable: a decoded record re-encodes to the same bytes")
    func encodingIsIdempotent() throws {
        let saved = try Self.lx19SavedFlight()
        let encoder = SavedFlight.makeEncoder()
        let once = try encoder.encode(saved)
        let twice = try encoder.encode(
            SavedFlight.makeDecoder().decode(SavedFlight.self, from: once))
        #expect(once == twice)
    }

    // MARK: - Observation binding (the calibration round trip)

    /// The whole point of the record: a crew observation, entered against a computed
    /// event, must still be bound to *that* event after the flight is saved, reloaded,
    /// and its report recomputed. The binding is the deterministic ``SolarEvent/id`` —
    /// if it drifted across recompute, every observation would orphan the first time a
    /// flight was reopened and the calibration set would rot silently.
    @Test("An observation survives save, reload, and recompute still bound to its event")
    func observationSurvivesRoundTrip() throws {
        var saved = try Self.lx19SavedFlight()
        let event = try #require(saved.report.events.first)
        let computed = try #require(event.time)

        // The crew logged the crossing 1:03 later than computed — the delta the whole
        // exercise exists to capture.
        let observedTime = computed.addingTimeInterval(63)
        saved.observations = [
            FlightObservation(
                kind: ObservationKind(event.kind),
                observedTime: observedTime,
                eventID: event.id,
                computedTime: computed,
                anchorSource: .scheduled,
                note: "first light, off the right wing",
                recordedAt: saved.savedAt)
        ]

        // Save → reload.
        let data = try SavedFlight.makeEncoder().encode(saved)
        let reloaded = try SavedFlight.makeDecoder().decode(SavedFlight.self, from: data)

        // The observation itself survived intact (ISO-8601 keeps whole milliseconds).
        #expect(reloaded.observations.count == 1)
        let reloadedObs = try #require(reloaded.observations.first)
        #expect(reloadedObs.eventID == event.id)
        #expect(reloadedObs.note == "first light, off the right wing")
        #expect(reloadedObs.anchorSource == .scheduled)  // the trust flag survives
        #expect(abs(reloadedObs.observedTime.timeIntervalSince(observedTime)) < 0.001)

        // Recompute from the reloaded plan, exactly as the detail screen does. With the
        // anchor unchanged the deterministic id matches exactly, so the matcher binds it
        // as `.exact` (not a rebind) onto the same kind at the same instant.
        let recomputed = SolarEventFinder().report(for: reloaded.plan)
        let resolved = try #require(
            ObservationMatcher.resolve(reloaded.observations, against: recomputed.events).first)
        #expect(resolved.binding == .exact)
        #expect(resolved.eventID == event.id)
        let boundEvent = try #require(recomputed.events.first { $0.id == resolved.eventID })
        #expect(boundEvent.kind == event.kind)

        // And the delta is recovered exactly (to within the millisecond the encoding keeps).
        let recoveredDelta = reloadedObs.observedTime.timeIntervalSince(
            try #require(boundEvent.time))
        #expect(abs(recoveredDelta - 63) < 0.002)
    }
}
