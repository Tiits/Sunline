import Foundation
import Testing

@testable import SunlineCore

/// Flight transfer: the export/import round trip that moves a saved flight — its
/// observations, provenance and anchor — from one device to another as its own
/// `SavedFlight` JSON.
///
/// The transfer *is* an encode on one side and a decode on the other, both through
/// ``SavedFlight/makeEncoder()`` / ``SavedFlight/makeDecoder()``, so these tests defend
/// the two properties the transfer relies on: files are routed by **content**, and a
/// carried observation survives the crossing bound to its event with its delta and its
/// anchor-source trust flag intact.
@Suite("FlightTransfer")
struct FlightTransferTests {

    // MARK: - Content classification (route by bytes, not extension)

    @Test("A saved-flight JSON is recognised as a transfer, whatever its name")
    func classifiesSavedFlightJSON() throws {
        let flight = try SavedFlightTests.lx19SavedFlight()
        let data = try SavedFlight.makeEncoder().encode(flight)
        #expect(FlightFileClassifier.classify(data) == .savedFlight)
        #expect(FlightFileClassifier.looksLikeSavedFlight(data))
        #expect(!FlightFileClassifier.hasPDFSignature(data))
    }

    @Test("A PDF is recognised by its signature, not routed as a transfer")
    func classifiesPDF() {
        // The `%PDF-` header a real OFP begins with, then arbitrary trailing bytes.
        let pdf = Data("%PDF-1.7\n%âãÏÓ\n1 0 obj\n".utf8)
        #expect(FlightFileClassifier.classify(pdf) == .pdf)
        #expect(FlightFileClassifier.hasPDFSignature(pdf))
        #expect(!FlightFileClassifier.looksLikeSavedFlight(pdf))
    }

    @Test("An unrelated file is unknown — never guessed into a pipeline")
    func classifiesUnknown() {
        #expect(FlightFileClassifier.classify(Data("not a flight".utf8)) == .unknown)
        // Well-formed JSON that isn't a saved flight is still not a transfer.
        #expect(FlightFileClassifier.classify(Data(#"{"hello":"world"}"#.utf8)) == .unknown)
        #expect(FlightFileClassifier.classify(Data()) == .unknown)
    }

    /// The loud-failure contract: a record from a newer app must still be *classified* as a
    /// saved flight, so the decoder is the thing that rejects it (with the version it saw),
    /// not the classifier silently dropping it as unknown.
    @Test("An unsupported-version record still classifies as a transfer, so it fails loudly")
    func unsupportedVersionStillClassifiesAsTransfer() throws {
        let flight = try SavedFlightTests.lx19SavedFlight()
        let data = try SavedFlight.makeEncoder().encode(flight)
        let bumped = try #require(
            String(data: data, encoding: .utf8)?
                .replacingOccurrences(of: "\"schemaVersion\" : 1", with: "\"schemaVersion\" : 2"))
        let bumpedData = Data(bumped.utf8)

        #expect(FlightFileClassifier.classify(bumpedData) == .savedFlight)
        #expect(throws: SavedFlightError.unsupportedSchemaVersion(found: 2, supported: 1)) {
            _ = try SavedFlight.makeDecoder().decode(SavedFlight.self, from: bumpedData)
        }
    }

    // MARK: - The round trip (observation, provenance and anchor survive the crossing)

    /// Export a flight carrying an observation, then import it as a fresh record on the
    /// far side and confirm the datum is untouched: same observed time and delta, same
    /// anchor-source trust flag, same event binding — and the same anchor and provenance.
    /// This is the transfer's whole point, so it is exercised, not reasoned about.
    @Test("A transferred flight keeps its observation, delta, anchor and provenance")
    func transferPreservesObservation() throws {
        var origin = try SavedFlightTests.lx19SavedFlight()
        let event = try #require(origin.report.events.first)
        let computed = try #require(event.time)

        // A crew observation logged 84 s after the computed crossing, against the manual
        // (actual) takeoff — the trust flag that marks it usable calibration.
        let observedTime = computed.addingTimeInterval(84)
        origin.observations = [
            FlightObservation(
                kind: ObservationKind(event.kind),
                observedTime: observedTime,
                eventID: event.id,
                computedTime: computed,
                anchorSource: .manual,
                note: "first light, right wing",
                recordedAt: origin.savedAt)
        ]

        // Export: the exact bytes a share would produce.
        let exported = try SavedFlight.makeEncoder().encode(origin)

        // Import on the far side: content routes it, and it decodes without re-derivation.
        #expect(FlightFileClassifier.classify(exported) == .savedFlight)
        let imported = try SavedFlight.makeDecoder().decode(SavedFlight.self, from: exported)

        // The anchor and provenance crossed unchanged — a transfer, not a re-import.
        #expect(imported.plan.anchor == origin.plan.anchor)
        #expect(imported.takeoffSource == origin.takeoffSource)
        #expect(imported.source == origin.source)
        #expect(imported.candidateTakeoffs.map(\.base) == origin.candidateTakeoffs.map(\.base))

        // The observation crossed intact.
        let obs = try #require(imported.observations.first)
        #expect(imported.observations.count == 1)
        #expect(obs.eventID == event.id)
        #expect(obs.anchorSource == .manual)
        #expect(obs.note == "first light, right wing")
        #expect(abs(obs.observedTime.timeIntervalSince(observedTime)) < 0.001)

        // Recompute on the far side, as the detail screen does. The deterministic event id
        // reproduces, so the matcher binds the observation `.exact` to the same crossing and
        // recovers the same delta — the observation is still bound to the right event.
        let recomputed = SolarEventFinder().report(for: imported.plan)
        let resolved = try #require(
            ObservationMatcher.resolve(imported.observations, against: recomputed.events).first)
        #expect(resolved.binding == .exact)
        #expect(resolved.eventID == event.id)
        let boundEvent = try #require(recomputed.events.first { $0.id == resolved.eventID })
        let delta = obs.observedTime.timeIntervalSince(try #require(boundEvent.time))
        #expect(abs(delta - 84) < 0.002)
    }
}
