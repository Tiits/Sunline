import Foundation
import Observation
import SunlineCore

/// The whole of the app's state for this checkpoint: the sample plan, the takeoff
/// anchor the user can move, and the resulting solar-event report.
///
/// Deliberately thin. The plan is fixed sample data; the only input is `takeoff`,
/// and re-anchoring is O(1), so every change recomputes the report from scratch and
/// records how long that took. The computation runs synchronously on the main actor
/// (this type is main-actor isolated) — see `recompute()` for why that is fine.
@MainActor
@Observable
final class FlightReportModel {

    /// Takeoff time (the plan anchor), in UTC. Moving it re-anchors and recomputes.
    var takeoff: Date {
        didSet { recompute() }
    }

    /// The current plan, re-anchored to `takeoff`. `nil` only if sample data failed
    /// to load (surfaced via `errorText`).
    private(set) var plan: FlightPlan?

    /// The most recent report for `plan`.
    private(set) var report: SolarEventReport?

    /// The instant the map and timeline are focused on — moved by scrubbing the
    /// timeline band. Reset on every recompute to the first event, or takeoff when
    /// there are none, so a fresh plan opens on the moment that matters.
    var selectedTime: Date = .distantPast

    /// Wall-clock time of the last `report(for:)` call, in milliseconds.
    private(set) var computeMilliseconds: Double = 0

    /// Measured cost of one scrub frame's map geometry (terminator + aircraft), in
    /// microseconds, filled in by the map once it appears. Zero until then.
    var mapScrubMicroseconds: Double = 0

    /// Measured cost of one rotation frame — a full re-projection of the land, route and
    /// markers at a new centre — in microseconds. Zero until the map appears.
    var mapReprojectMicroseconds: Double = 0

    /// A load/compute failure to show instead of a report, or `nil` when healthy.
    private(set) var errorText: String?

    /// The report rendered through the shared `SunlineCore` formatter — the exact
    /// string the acceptance check pins.
    var reportText: String { report?.formattedText ?? "" }

    private let basePlan: FlightPlan?
    private let finder = SolarEventFinder()

    init() {
        let takeoff = SampleFlightPlan.lx19Takeoff
        self.takeoff = takeoff
        do {
            self.basePlan = try SampleFlightPlan.lx19(takeoff: takeoff)
        } catch {
            self.basePlan = nil
            self.errorText = String(describing: error)
        }
        recompute()
    }

    /// Re-anchor the sample plan to `takeoff` and recompute the report, timing it.
    ///
    /// Runs on the main actor. The scan is a ~800-sample grid over the flight window
    /// with a handful of bisections; measured well under a frame on device (see the
    /// on-screen figure), so there is no reason to hop off the main actor and pay the
    /// added complexity. `SolarEventFinder` and the report types are `Sendable`, so
    /// moving this to a background task later would compile unchanged if a heavier
    /// route ever justified it.
    func recompute() {
        guard let basePlan else { return }
        let plan = basePlan.reAnchored(to: takeoff)
        var report = SolarEventReport(events: [], nearMisses: [])
        let elapsed = ContinuousClock().measure {
            report = finder.report(for: plan)
        }
        self.plan = plan
        self.report = report
        self.computeMilliseconds = elapsed.milliseconds
        self.errorText = nil
        // Open on the first event, or takeoff when there is none (or it is
        // indeterminable), so the map starts on the moment worth looking at.
        self.selectedTime = report.events.first?.time ?? plan.startTime
    }
}

extension Duration {
    /// This duration in milliseconds as a `Double`.
    fileprivate var milliseconds: Double {
        let (seconds, attoseconds) = components
        return Double(seconds) * 1_000 + Double(attoseconds) * 1e-15
    }
}
