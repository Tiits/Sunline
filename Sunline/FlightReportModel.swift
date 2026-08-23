import Foundation
import Observation
import SunlineCore

/// The state of one open flight: a base plan, the takeoff anchor the crew can move,
/// which OFP time base that anchor came from, and the resulting solar-event report.
///
/// Re-anchoring is O(1), so every takeoff change recomputes the report from scratch and
/// records how long that took. The computation runs synchronously on the main actor —
/// see `recompute()`. Import runs elsewhere (`OFPImportService`), off the main actor;
/// by the time a plan reaches this model the heavy work is done.
///
/// **Re-anchoring a saved flight persists automatically.** Adjusting the takeoff for a
/// departure slip is the point of the app, and a saved flight has no Save button, so any
/// takeoff or observation change on a saved flight is written straight back through
/// ``persist``. Observations survive because they store an observed *time* (a fact) and
/// rebind to the recomputed events by kind (see ``SunlineCore/ObservationMatcher``).
@MainActor
@Observable
final class FlightReportModel {

    /// Takeoff time (the plan anchor), UTC. Change it through ``setTakeoff(_:source:)``.
    private(set) var takeoff: Date
    /// Which base ``takeoff`` currently reflects. `.manual` once the crew dials a time.
    private(set) var takeoffSource: TakeoffSource

    /// The OFP's time bases, offered as one-tap choices; empty for the sample.
    let candidateTakeoffs: [SuggestedTakeoff]
    /// The OFP identity this flight was imported from, or `nil` (sample).
    let source: FlightPlanSource?
    /// Whether this is the bundled sample rather than a real flight.
    let isSample: Bool
    /// The record id if this flight is already in the library, else `nil`.
    private(set) var savedID: UUID?
    /// When the record was first written (saved flights only) — preserved so a
    /// re-anchor or observation edit does not restamp the flight's save time.
    private let savedAt: Date?
    /// Crew observations recorded against this flight. Mutated in place by
    /// ``recordObservation(for:observedTime:note:existingObservationID:)`` /
    /// ``deleteObservation(id:)``.
    private(set) var observations: [FlightObservation]
    /// The report as stored at save time (saved flights only) — the audit copy the live
    /// recompute is checked against.
    let storedReport: SolarEventReport?
    /// Measured import wall-clock time, if this flight was just imported.
    let importMilliseconds: Double?

    /// The current plan, re-anchored to ``takeoff``.
    private(set) var plan: FlightPlan?
    /// The most recent report for ``plan``.
    private(set) var report: SolarEventReport?

    /// The instant the map and timeline are focused on. Reset on every recompute.
    var selectedTime: Date = .distantPast

    /// Wall-clock time of the last `report(for:)` call, in milliseconds.
    private(set) var computeMilliseconds: Double = 0
    /// Measured cost of one scrub frame's map geometry, in microseconds.
    var mapScrubMicroseconds: Double = 0
    /// Measured cost of one rotation frame, in microseconds.
    var mapReprojectMicroseconds: Double = 0

    /// The report rendered through the shared formatter — the acceptance string.
    var reportText: String { report?.formattedText ?? "" }

    /// Whether this flight can still be saved (not the sample, not already saved).
    var canSave: Bool { savedID == nil && !isSample }

    private let basePlan: FlightPlan
    private let finder = SolarEventFinder()
    /// Writes the record to the library. For an import this is the first save (via the
    /// Save button); for a saved flight it is the auto-persist of a re-anchor or an
    /// observation change.
    private let persist: (SavedFlight) -> Void

    init(context: FlightContext, persist: @escaping (SavedFlight) -> Void) {
        self.basePlan = context.basePlan
        self.takeoff = context.basePlan.anchor
        self.takeoffSource = context.takeoffSource
        self.candidateTakeoffs = context.candidateTakeoffs
        self.source = context.source
        self.isSample = context.isSample
        self.savedID = context.savedID
        self.savedAt = context.savedAt
        self.observations = context.observations
        self.storedReport = context.storedReport
        self.importMilliseconds = context.importMilliseconds
        self.persist = persist
        recompute()
    }

    /// Move the takeoff and attribute where it came from. A base chip passes the base;
    /// the DatePicker passes `.manual`. For a saved flight the re-anchor is persisted
    /// immediately — adjusting for a slip should stick without a Save step.
    func setTakeoff(_ date: Date, source: TakeoffSource) {
        applyTakeoff(date, source: source)
        autoPersistIfSaved()
    }

    /// Re-anchor and recompute **without** persisting — the shared body of
    /// ``setTakeoff(_:source:)`` and the combined record-with-takeoff path, so setting
    /// the actual takeoff while recording an observation writes the library only once.
    private func applyTakeoff(_ date: Date, source: TakeoffSource) {
        takeoff = date
        takeoffSource = source
        recompute()
    }

    /// Persist the current state — the initial save of an imported flight (the Save
    /// button). A no-op if the plan/report are not ready.
    func save() {
        if let snapshot = snapshot() { persist(snapshot) }
    }

    /// A `SavedFlight` snapshot of the current state, ready to persist. Preserves the
    /// record id and original save time for a flight already in the library; mints a new
    /// id and stamps `savedAt` for a first save. Always carries the current observations.
    func snapshot() -> SavedFlight? {
        guard let plan, let report else { return nil }
        return SavedFlight(
            id: savedID ?? UUID(),
            savedAt: savedAt ?? Date(),
            plan: plan,
            takeoffSource: takeoffSource,
            candidateTakeoffs: candidateTakeoffs,
            source: source,
            report: report,
            observations: observations)
    }

    // MARK: - Observations

    /// Whether this flight is already in the library.
    var isSaved: Bool { savedID != nil }

    /// Whether crew observations can be entered — only for a flight that is already in
    /// the library, so an observation persists the moment it is made. The sample and a
    /// not-yet-saved import offer no "I saw this" affordance.
    var canRecordObservations: Bool { isSaved }

    /// The stored observations resolved against the current report: exact where the
    /// anchor is unchanged, rebound where it moved, unmatched where the crossing is gone.
    var resolvedObservations: [ResolvedObservation] {
        ObservationMatcher.resolve(observations, against: report?.events ?? [])
    }

    /// The observation currently bound to `eventID` (exact or rebound), if any.
    func resolvedObservation(for eventID: SolarEvent.ID) -> ResolvedObservation? {
        resolvedObservations.first { $0.eventID == eventID }
    }

    /// Observations that no longer match any event of their kind — kept, never dropped,
    /// and surfaced so the crew sees them rather than losing the datum silently.
    var unmatchedObservations: [FlightObservation] {
        resolvedObservations.filter { $0.binding == .unmatched }.map(\.observation)
    }

    /// Record — or replace — the crew's observation of one event, and persist. Binds to
    /// `event` (re-homing a previously rebound observation to the current crossing), stores
    /// the event's computed time as the delta reference plus the anchor source it was taken
    /// against, and restamps `recordedAt` to now. `existingObservationID` identifies the
    /// observation being edited, if any.
    ///
    /// If `settingTakeoff` is non-nil the flight is first re-anchored to that manual time
    /// (the crew supplying the actual takeoff as they log the crossing) — the captured
    /// `event` is then stale, so the observation binds to the recomputed same-kind event
    /// nearest the observed time, and the recorded `anchorSource` becomes `.manual`.
    func recordObservation(
        for event: SolarEvent, observedTime: Date, note: String?,
        existingObservationID: FlightObservation.ID?, settingTakeoff: Date? = nil
    ) {
        guard canRecordObservations else { return }
        var target = event
        if let settingTakeoff {
            applyTakeoff(settingTakeoff, source: .manual)  // recompute now; persist once, below
            target = nearestEvent(kind: event.kind, to: observedTime) ?? event
        }
        let trimmed = note?.trimmingCharacters(in: .whitespacesAndNewlines)
        let observation = FlightObservation(
            id: existingObservationID ?? UUID(),
            kind: ObservationKind(target.kind),
            observedTime: observedTime,
            eventID: target.id,
            computedTime: target.time,
            anchorSource: takeoffSource,
            note: (trimmed?.isEmpty ?? true) ? nil : trimmed,
            recordedAt: Date())
        // Drop the one being edited and any other already bound to this event (one per event).
        observations.removeAll { $0.id == existingObservationID || $0.eventID == target.id }
        observations.append(observation)
        autoPersistIfSaved()
    }

    /// The computed time of the `kind` event nearest `observedTime` **if** the flight were
    /// anchored at `takeoff` — a throwaway recompute for previewing "set actual takeoff" in
    /// the entry sheet, so the delta shown is honest before anything is committed. No state
    /// change, no persistence.
    func projectedEventTime(
        kind: SolarEventKind, near observedTime: Date, ifAnchoredAt takeoff: Date
    )
        -> Date?
    {
        finder.report(for: basePlan.reAnchored(to: takeoff)).events
            .filter { $0.kind == kind }
            .min { closeness($0, observedTime) < closeness($1, observedTime) }?
            .time
    }

    /// The `kind` event of the current report nearest `time`.
    private func nearestEvent(kind: SolarEventKind, to time: Date) -> SolarEvent? {
        (report?.events ?? [])
            .filter { $0.kind == kind }
            .min { closeness($0, time) < closeness($1, time) }
    }

    private func closeness(_ event: SolarEvent, _ time: Date) -> TimeInterval {
        abs((event.time ?? time).timeIntervalSince(time))
    }

    /// Remove an observation by its own id and persist.
    func deleteObservation(id: FlightObservation.ID) {
        guard canRecordObservations else { return }
        observations.removeAll { $0.id == id }
        autoPersistIfSaved()
    }

    /// Write the current state back to the library, but only for a flight already saved.
    private func autoPersistIfSaved() {
        guard isSaved, let snapshot = snapshot() else { return }
        persist(snapshot)
    }

    /// Whether the live recompute re-encodes to exactly the stored report — the reload
    /// integrity check. `nil` when there is nothing to compare, or when the takeoff has
    /// been moved off the saved anchor (the reports are then *expected* to differ, so the
    /// check is moot — it holds precisely when the anchor is unchanged and ids match).
    func reloadMatchesStored() -> Bool? {
        guard let storedReport, let report, takeoff == basePlan.anchor else { return nil }
        let encoder = SavedFlight.makeEncoder()
        guard let stored = try? encoder.encode(storedReport),
            let live = try? encoder.encode(report)
        else { return nil }
        return stored == live
    }

    /// Re-anchor the base plan to ``takeoff`` and recompute the report, timing it.
    private func recompute() {
        let plan = basePlan.reAnchored(to: takeoff)
        var report = SolarEventReport(events: [], nearMisses: [])
        let elapsed = ContinuousClock().measure {
            report = finder.report(for: plan)
        }
        self.plan = plan
        self.report = report
        self.computeMilliseconds = elapsed.milliseconds
        // Open on the first event, or takeoff when there is none, so the map starts on
        // the moment worth looking at.
        self.selectedTime = report.events.first?.time ?? plan.startTime
    }
}
