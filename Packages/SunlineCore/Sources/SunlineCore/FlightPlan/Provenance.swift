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

/// Confidence in a **dead-reckoned** (`.derived`) coordinate, distinct from
/// provenance: two derived points can be reckoned to very different accuracy.
///
/// `.high` is the ordinary case — a straight (DCT/airway) leg dead-reckoned inside a
/// run that closed onto its known endpoint within the rounding error budget. `.low`
/// flags a point the model reckoned but trusts less, for a reason the UI should
/// surface rather than hide (see [[surface-uncertainty-no-silent-drops]]):
///
/// - its inbound leg is a **procedure** (SID/STAR), which is a curved published
///   track, so the printed track+distance do not describe a straight leg; or
/// - it sits in a run whose closure **exceeded the error budget** (a curved leg or a
///   bad datum somewhere in the run), so the run was placed by forward dead
///   reckoning without distributing the misclosure; or
/// - it sits in an **open** run with no closing anchor to check against.
///
/// Only meaningful when the coordinate's provenance is `.derived`; `.high` otherwise.
public enum DerivedConfidence: String, Sendable, Hashable, Codable {
    case high
    case low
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
