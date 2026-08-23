import Foundation
import SunlineCore

/// One-line presentation strings shared by the library rows and the detail header.
/// Pure formatting over the domain types — no astronomy, no state.
enum FlightSummary {

    /// Flight number if known, else the plan name, else a generic label.
    static func title(name: String?, source: FlightPlanSource?) -> String {
        source?.flightNumber ?? name ?? "Flight"
    }

    /// `KEWR → LSZH` from the terminals.
    static func route(_ plan: FlightPlan) -> String {
        let departure = plan.departure?.identifier ?? "—"
        let arrival = plan.arrival?.identifier ?? "—"
        return "\(departure) → \(arrival)"
    }

    /// The flight's calendar date, UTC (`Aug 18, 2026`).
    static func dateLine(_ plan: FlightPlan) -> String {
        plan.startTime.formatted(Date.FormatStyle(date: .abbreviated, timeZone: .gmt))
    }

    /// A one-line event summary for a saved flight: `Sunrise 06:10Z` (multiple events
    /// joined), or a plain statement when there are none.
    static func events(_ report: SolarEventReport) -> String {
        guard !report.events.isEmpty else {
            return report.nearMisses.isEmpty
                ? "No sunrise or sunset" : "Grazed the horizon"
        }
        return
            report.events
            .map { "\($0.kind == .sunrise ? "Sunrise" : "Sunset") \(clock($0.time))" }
            .joined(separator: " · ")
    }

    /// Full description of where a takeoff anchor came from (the picker subtitle).
    static func takeoffSourceDescription(_ source: TakeoffSource) -> String {
        switch source {
        case .scheduled: return "scheduled off-block + taxi"
        case .estimated: return "estimated off-block + taxi"
        case .atc: return "ATC EOBT + taxi"
        case .manual: return "manual time"
        case .sample: return "sample"
        }
    }

    /// Short name of a takeoff source — for a compact flag on an observation.
    static func takeoffSourceName(_ source: TakeoffSource) -> String {
        switch source {
        case .scheduled: return "scheduled"
        case .estimated: return "estimated"
        case .atc: return "ATC"
        case .manual: return "manual"
        case .sample: return "sample"
        }
    }

    /// `HH:mmZ`, or `—:—Z` for an indeterminable time.
    static func clock(_ date: Date?) -> String {
        guard let date else { return "—:—Z" }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let c = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02dZ", c.hour ?? 0, c.minute ?? 0)
    }
}
