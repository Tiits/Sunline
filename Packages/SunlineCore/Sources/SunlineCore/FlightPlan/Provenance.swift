import Foundation

/// Where a waypoint field's current value came from.
///
/// Three consumers need this and it is carried in the data model now, before any
/// of them exist: the UI marks user-overridden fields; the event finder will
/// weight a user-entered coordinate above a dead-reckoned one; and a later OFP
/// release (the reference plan is "RLS 6") must *merge* against an edited plan
/// rather than overwrite it. This milestone only records provenance — it does not
/// act on it.
public enum Provenance: String, Sendable, Hashable, Codable {
    /// Transcribed from the source flight plan.
    case imported
    /// Hand-edited by the user.
    case userEntered
    /// Computed by the model (e.g. a future dead-reckoned coordinate).
    case derived
}

/// Per-field provenance for a ``Waypoint``'s user-editable fields.
public struct WaypointProvenance: Sendable, Hashable, Codable {
    public var identifier: Provenance
    public var coordinate: Provenance
    public var elapsed: Provenance
    public var vertical: Provenance
    public var legDistance: Provenance

    public init(
        identifier: Provenance = .imported,
        coordinate: Provenance = .imported,
        elapsed: Provenance = .imported,
        vertical: Provenance = .imported,
        legDistance: Provenance = .imported
    ) {
        self.identifier = identifier
        self.coordinate = coordinate
        self.elapsed = elapsed
        self.vertical = vertical
        self.legDistance = legDistance
    }

    /// Every field with the same provenance — e.g. `WaypointProvenance(uniform: .imported)`
    /// for a freshly imported waypoint.
    public init(uniform provenance: Provenance) {
        self.init(
            identifier: provenance,
            coordinate: provenance,
            elapsed: provenance,
            vertical: provenance,
            legDistance: provenance
        )
    }
}
