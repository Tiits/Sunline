import Foundation

/// How a stored ``FlightObservation`` resolved against the current, freshly recomputed
/// ``SolarEventReport``.
public enum ObservationBinding: String, Sendable, Hashable {
    /// Bound to the event whose id it was recorded against — the anchor is unchanged, so
    /// the deterministic id still resolves exactly. This is the byte-identical-reload case.
    case exact
    /// The recorded event id was not found (the takeoff was re-anchored, shifting every
    /// crossing time and therefore its id), so the observation was rebound to the nearest
    /// event of the same kind. The observed time is unchanged; the delta simply recomputes.
    case rebound
    /// No event of the observation's kind exists in the current report — re-anchoring
    /// moved the flight window off the crossing entirely. The observation is **kept**, not
    /// dropped: an observation the model can no longer place is still data.
    case unmatched
}

/// One stored observation paired with the event it now resolves to.
public struct ResolvedObservation: Sendable, Hashable, Identifiable {
    public var id: FlightObservation.ID { observation.id }
    public var observation: FlightObservation
    /// The event it is currently bound to, or `nil` when ``binding`` is `.unmatched`.
    public var eventID: SolarEvent.ID?
    public var binding: ObservationBinding

    public init(
        observation: FlightObservation, eventID: SolarEvent.ID?, binding: ObservationBinding
    ) {
        self.observation = observation
        self.eventID = eventID
        self.binding = binding
    }
}

/// Binds saved crew observations to the events of a freshly recomputed report.
///
/// The report is recomputed on every load and after every re-anchor, so this runs each
/// time to decide which crossing each observation belongs to now. The rule, in order:
///
/// 1. **Exact id.** If the recorded ``FlightObservation/eventID`` is present in the
///    report, bind to it. Unchanged anchor ⇒ every observation lands here.
/// 2. **Rebind.** Otherwise bind to the nearest not-yet-taken event of the **same kind**
///    (nearest by the recorded computed time, the crossing's position when logged). This
///    recovers an observation whose anchor moved.
/// 3. **Unmatched.** If no same-kind event is available, keep the observation, bound to
///    nothing.
///
/// Each event is claimed by at most one observation (exacts first, then nearest rebinds),
/// so nothing is silently hidden behind another binding.
public enum ObservationMatcher {

    public static func resolve(
        _ observations: [FlightObservation], against events: [SolarEvent]
    ) -> [ResolvedObservation] {
        let eventsByID = Dictionary(
            events.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first }
        )
        var taken: Set<SolarEvent.ID> = []
        var exact: [ResolvedObservation] = []
        var pending: [FlightObservation] = []

        // Pass 1 — exact id matches define the unchanged-anchor case and take priority.
        for observation in observations {
            if let id = observation.eventID, eventsByID[id] != nil, !taken.contains(id) {
                taken.insert(id)
                exact.append(
                    ResolvedObservation(observation: observation, eventID: id, binding: .exact))
            } else {
                pending.append(observation)
            }
        }

        // Pass 2 — rebind each remainder to the nearest same-kind event still available.
        var rebound: [ResolvedObservation] = []
        for observation in pending {
            let kind = observation.kind.solarEventKind
            let reference = observation.computedTime ?? observation.observedTime
            let nearest =
                events
                .filter { $0.kind == kind && !taken.contains($0.id) }
                .min { distance($0, from: reference) < distance($1, from: reference) }
            if let nearest {
                taken.insert(nearest.id)
                rebound.append(
                    ResolvedObservation(
                        observation: observation, eventID: nearest.id, binding: .rebound))
            } else {
                rebound.append(
                    ResolvedObservation(observation: observation, eventID: nil, binding: .unmatched)
                )
            }
        }

        return exact + rebound
    }

    /// Absolute time gap between an event and a reference instant; an event with no time
    /// (indeterminable) is deprioritised but still eligible if it is the only candidate.
    private static func distance(_ event: SolarEvent, from reference: Date) -> TimeInterval {
        guard let time = event.time else { return .greatestFiniteMagnitude }
        return abs(time.timeIntervalSince(reference))
    }
}
