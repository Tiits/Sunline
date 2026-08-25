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

    // MARK: - Date encoding idempotency (the byte-identity contract's floor)

    /// The whole determinism story rests on the date codec being a fixed point under a
    /// decode round-trip. `ISO8601FormatStyle`'s fractional formatter is not — it
    /// truncates the sub-millisecond remainder, so a raw computed instant and its
    /// decode-then-re-encode disagree by a millisecond for roughly half of all instants
    /// (a waypoint edit surfaced this by landing a sunrise on a boundary). The stable
    /// codec rounds to nearest millisecond on an exact grid; this sweeps a dense range of
    /// sub-millisecond instants and requires every one to survive a round-trip unchanged.
    @Test("The saved-flight date codec is idempotent across a dense sub-millisecond sweep")
    func dateCodecIsMillisecondIdempotent() throws {
        // Start on a whole second near the LX19 window, step by an irrational-ish fraction
        // of a millisecond so the sweep visits every rounding boundary.
        let start = try SavedFlight.parseMillisecondStable("2026-08-18T00:00:00.000Z")
            .timeIntervalSinceReferenceDate
        var drift = 0
        for i in 0..<200_000 {
            let date = Date(
                timeIntervalSinceReferenceDate: start + Double(i) * 0.000131 + 0.0000173)
            let encoded = SavedFlight.millisecondStableString(date)
            let reencoded = SavedFlight.millisecondStableString(
                try SavedFlight.parseMillisecondStable(encoded))
            if encoded != reencoded { drift += 1 }
        }
        #expect(drift == 0)
        // Existing fixture-precision strings decode and re-encode to themselves.
        for raw in [
            "2026-08-18T06:18:46.405Z", "2026-08-18T01:33:00.000Z", "2026-08-18T02:04:00.000Z",
        ] {
            let round = SavedFlight.millisecondStableString(
                try SavedFlight.parseMillisecondStable(raw))
            #expect(round == raw)
        }
    }

    // MARK: - Editing a waypoint (the same mechanism as re-anchoring)

    /// The last resolved fix comfortably (>10 min) before the crossing — a safe anchor
    /// for a tail shift that will drag the crossing along with it.
    private static func fixBeforeCrossing(_ plan: FlightPlan, _ eventTime: Date) throws -> Waypoint
    {
        let eventElapsed = eventTime.timeIntervalSince(plan.startTime)
        return try #require(
            plan.waypoints.last { $0.isResolved && $0.elapsed < eventElapsed - 600 })
    }

    /// Requirement 4: editing a waypoint time recomputes the report, so the crossing —
    /// and its deterministic id — move. An observation recorded against the old id must
    /// survive, rebind to the moved crossing by kind, and re-measure its delta — exactly
    /// as a re-anchor does. The edit runs through the same validating core path the
    /// editor uses (`shiftingElapsed`, itself composed of `replacingWaypoint`).
    @Test("Editing a waypoint before the crossing rebinds a carried observation")
    func editingBeforeCrossingRebindsObservation() throws {
        let saved = try Self.lx19SavedFlight()
        let event = try #require(saved.report.events.first)
        #expect(event.kind == .sunrise)
        let computed = try #require(event.time)

        // The crew logged the crossing 90 s late — the datum that must not be lost.
        let observation = FlightObservation(
            kind: ObservationKind(event.kind), observedTime: computed.addingTimeInterval(90),
            eventID: event.id, computedTime: computed, anchorSource: .manual,
            note: "off the right wing", recordedAt: saved.savedAt)

        // Shift the tail of the flight (from a fix before the crossing) 15 minutes later.
        let anchor = try Self.fixBeforeCrossing(saved.plan, computed)
        let editedPlan = try saved.plan.shiftingElapsed(afterWaypointID: anchor.id, by: 15 * 60)
        let editedReport = SolarEventFinder().report(for: editedPlan)
        let moved = try #require(editedReport.events.first { $0.kind == .sunrise })
        let movementSeconds = try #require(moved.time).timeIntervalSince(computed)
        print(
            "[SavedFlight] tail shift +15:00 before crossing moved the sunrise by "
                + "\(String(format: "%+.0f", movementSeconds)) s")

        // The crossing genuinely moved, so its id changed and the exact reference is gone.
        #expect(moved.id != event.id)
        #expect(abs(movementSeconds) > 30)  // a real move, not grid noise

        // The observation survives, rebinds by kind to the moved crossing, and its delta
        // recomputes against the new computed time (the observed time — the fact — is fixed).
        let resolved = try #require(
            ObservationMatcher.resolve([observation], against: editedReport.events).first)
        #expect(resolved.binding == .rebound)
        #expect(resolved.eventID == moved.id)
        let newDelta = observation.observedTime.timeIntervalSince(try #require(moved.time))
        #expect(abs(newDelta - (90 - movementSeconds)) < 0.001)
    }

    /// The sanity check the brief calls for, from the other side: shifting the tail from
    /// a fix *after* the crossing leaves the crossing's timing — and so the event and its
    /// id — untouched, and the observation stays bound `.exact`.
    @Test("Editing a waypoint after the crossing leaves the event and its binding intact")
    func editingAfterCrossingLeavesEventUnchanged() throws {
        let saved = try Self.lx19SavedFlight()
        let event = try #require(saved.report.events.first)
        let computed = try #require(event.time)
        let observation = FlightObservation(
            kind: ObservationKind(event.kind), observedTime: computed.addingTimeInterval(90),
            eventID: event.id, computedTime: computed, anchorSource: .manual,
            recordedAt: saved.savedAt)

        // Anchor on the first resolved fix well *after* the crossing.
        let eventElapsed = computed.timeIntervalSince(saved.plan.startTime)
        let anchor = try #require(
            saved.plan.waypoints.first { $0.isResolved && $0.elapsed > eventElapsed + 600 })
        let editedPlan = try saved.plan.shiftingElapsed(afterWaypointID: anchor.id, by: 15 * 60)
        let editedReport = SolarEventFinder().report(for: editedPlan)
        let stillThere = try #require(editedReport.events.first { $0.kind == .sunrise })

        // Untouched: same id, same time.
        #expect(stillThere.id == event.id)
        #expect(stillThere.time == event.time)
        let resolved = try #require(
            ObservationMatcher.resolve([observation], against: editedReport.events).first)
        #expect(resolved.binding == .exact)
    }

    /// A saved flight's report is recomputed on load, so the byte-identical-reload
    /// guarantee must still hold *after* an edit. Build the record from the edited plan,
    /// save → reload → recompute, and confirm the recompute reproduces the stored report
    /// exactly — the property the detail screen's reload check depends on.
    @Test("A byte-identical reload still holds after a waypoint edit")
    func reloadIsByteIdenticalAfterEdit() throws {
        let base = try Self.lx19SavedFlight()
        let editedPlan = try base.plan.shiftingElapsed(afterWaypointID: "H4750", by: 15 * 60)
        let editedReport = SolarEventFinder().report(for: editedPlan)
        let edited = SavedFlight(
            id: base.id, savedAt: base.savedAt, plan: editedPlan,
            takeoffSource: base.takeoffSource, candidateTakeoffs: base.candidateTakeoffs,
            source: base.source, report: editedReport, observations: [])

        let data = try SavedFlight.makeEncoder().encode(edited)
        let reloaded = try SavedFlight.makeDecoder().decode(SavedFlight.self, from: data)
        let recomputed = SolarEventFinder().report(for: reloaded.plan)

        let encoder = SavedFlight.makeEncoder()
        let storedBytes = try encoder.encode(reloaded.report)
        let recomputedBytes = try encoder.encode(recomputed)
        #expect(storedBytes == recomputedBytes)
        #expect(reloaded.report.events.map(\.id) == recomputed.events.map(\.id))
    }
}
