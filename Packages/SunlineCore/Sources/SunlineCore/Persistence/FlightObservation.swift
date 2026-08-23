import Foundation

/// The kind of horizon event a crew member observed. Mirrors ``SolarEventKind``
/// today; kept a distinct type so the *observation* vocabulary can grow (first
/// light, a specific twilight band) without disturbing the finder's event kinds or
/// forcing a schema bump.
public enum ObservationKind: String, Sendable, Hashable, Codable, CaseIterable {
    case sunrise
    case sunset
}

/// A crew observation of an actual horizon event — the ground truth the empirical
/// depression model is calibrated against.
///
/// Not enterable yet; the type exists now so the record format does not need
/// migrating the day entry is added (an empty `observations` array today).
///
/// ``eventID`` binds the observation to the computed ``SolarEvent`` it was made
/// against — the reason that event id must be **deterministic**: the report is
/// recomputed on every load, and a per-run random id would orphan this reference the
/// first time the flight was reopened. It is optional because the observation may not
/// match any predicted event (the crew saw a crossing the model missed), which is
/// itself signal worth keeping rather than discarding.
public struct FlightObservation: Sendable, Hashable, Codable, Identifiable {
    /// Stable identity of the observation record itself.
    public var id: UUID
    /// What was observed.
    public var kind: ObservationKind
    /// The observed instant, UTC.
    public var observedTime: Date
    /// The computed event this observation is paired with, or `nil` if unmatched.
    public var eventID: SolarEvent.ID?
    /// Free-text note from the observer.
    public var note: String?
    /// When the observation was entered.
    public var recordedAt: Date

    public init(
        id: UUID = UUID(),
        kind: ObservationKind,
        observedTime: Date,
        eventID: SolarEvent.ID? = nil,
        note: String? = nil,
        recordedAt: Date
    ) {
        self.id = id
        self.kind = kind
        self.observedTime = observedTime
        self.eventID = eventID
        self.note = note
        self.recordedAt = recordedAt
    }
}
