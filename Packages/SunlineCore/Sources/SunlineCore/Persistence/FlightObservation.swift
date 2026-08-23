import Foundation

/// The kind of horizon event a crew member observed. Mirrors ``SolarEventKind``
/// today; kept a distinct type so the *observation* vocabulary can grow (first
/// light, a specific twilight band) without disturbing the finder's event kinds or
/// forcing a schema bump.
public enum ObservationKind: String, Sendable, Hashable, Codable, CaseIterable {
    case sunrise
    case sunset

    /// The finder's matching event kind — kept in sync by identical raw values.
    public var solarEventKind: SolarEventKind {
        self == .sunrise ? .sunrise : .sunset
    }

    /// The observation kind for a finder event kind.
    public init(_ eventKind: SolarEventKind) {
        self = eventKind == .sunrise ? .sunrise : .sunset
    }
}

/// A crew observation of an actual horizon event — the ground truth the empirical
/// depression model is calibrated against.
///
/// Not enterable yet; the type exists now so the record format does not need
/// migrating the day entry is added (an empty `observations` array today).
///
/// ``eventID`` binds the observation to the computed ``SolarEvent`` it was made
/// against. That id is deterministic (see ``StableIdentifier``) but derives from the
/// crossing **time**, so re-anchoring the flight — the normal case of adjusting for a
/// departure slip — changes it and the exact reference no longer resolves. That is not
/// a reason to lock the anchor: the observation stores an observed *time*, a fact that
/// does not move; only the computed time shifts. So ``kind`` and ``computedTime`` are
/// kept alongside ``eventID`` precisely so a re-anchored observation can be **rebound**
/// to the nearest event of the same kind rather than orphaned (see ``ObservationMatcher``).
/// ``eventID`` is optional because the observation may match no predicted event at all —
/// the crew saw a crossing the model missed — which is itself signal worth keeping.
public struct FlightObservation: Sendable, Hashable, Codable, Identifiable {
    /// Stable identity of the observation record itself.
    public var id: UUID
    /// What was observed.
    public var kind: ObservationKind
    /// The observed instant, UTC — the fact that does not change when the flight is
    /// re-anchored. The whole point of the record.
    public var observedTime: Date
    /// The computed event this observation is paired with, or `nil` if unmatched.
    public var eventID: SolarEvent.ID?
    /// The event's computed time at the moment of recording. Kept so a re-anchored
    /// observation can rebind to the nearest same-kind event, and as provenance of what
    /// the model predicted when the crew logged the crossing. `nil` when the event's
    /// timing was indeterminable at recording.
    public var computedTime: Date?
    /// The takeoff source the flight was anchored to when this was recorded — the datum's
    /// **trust flag**. An observation is only usable calibration against the *actual*
    /// takeoff (`.manual`, dialled in by the crew): a wrong anchor of an hour produces a
    /// half-hour delta that measures the delay, not the depression residual. Recorded
    /// against a `.scheduled` / `.estimated` / `.atc` placeholder, the datum must be
    /// excluded or corrected when the empirical model is fitted, and after the fact there
    /// is no other way to tell which were which. `nil` on records written before this
    /// field existed.
    public var anchorSource: TakeoffSource?
    /// Free-text note from the observer.
    public var note: String?
    /// When the observation was entered.
    public var recordedAt: Date

    public init(
        id: UUID = UUID(),
        kind: ObservationKind,
        observedTime: Date,
        eventID: SolarEvent.ID? = nil,
        computedTime: Date? = nil,
        anchorSource: TakeoffSource? = nil,
        note: String? = nil,
        recordedAt: Date
    ) {
        self.id = id
        self.kind = kind
        self.observedTime = observedTime
        self.eventID = eventID
        self.computedTime = computedTime
        self.anchorSource = anchorSource
        self.note = note
        self.recordedAt = recordedAt
    }
}
