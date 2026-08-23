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

    init(context: FlightContext) {
        self.basePlan = context.basePlan
        self.takeoff = context.basePlan.anchor
        self.takeoffSource = context.takeoffSource
        self.candidateTakeoffs = context.candidateTakeoffs
        self.source = context.source
        self.isSample = context.isSample
        self.savedID = context.savedID
        self.storedReport = context.storedReport
        self.importMilliseconds = context.importMilliseconds
        recompute()
    }

    /// Move the takeoff and attribute where it came from. A base chip passes the base;
    /// the DatePicker passes `.manual`.
    func setTakeoff(_ date: Date, source: TakeoffSource) {
        takeoff = date
        takeoffSource = source
        recompute()
    }

    /// A `SavedFlight` snapshot of the current state, ready to persist.
    func snapshot() -> SavedFlight? {
        guard let plan, let report else { return nil }
        return SavedFlight(
            savedAt: Date(),
            plan: plan,
            takeoffSource: takeoffSource,
            candidateTakeoffs: candidateTakeoffs,
            source: source,
            report: report,
            observations: [])
    }

    /// Whether the live recompute re-encodes to exactly the stored report — the reload
    /// integrity check. `nil` when there is no stored report to compare against.
    func reloadMatchesStored() -> Bool? {
        guard let storedReport, let report else { return nil }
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
