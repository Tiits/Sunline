import Foundation

/// A single point along a planned flight: an identifier, an optional position,
/// a cumulative time from the plan's anchor, and a vertical state.
///
/// Timing is stored as **cumulative elapsed** from the plan anchor, not as an
/// absolute date — that is what makes re-anchoring O(1) (see ``FlightPlan``).
///
/// A waypoint may be *unresolved*: some named fixes are printed in an OFP with no
/// coordinate. Such a waypoint is **retained** with everything else it carries
/// (identifier, time, level, leg distance) — never dropped — and its position is
/// interpolated across from the flanking resolved points, with the approximation
/// error surfaced as an ``UnresolvedGap``. Dead reckoning, which will resolve the
/// coordinate later, is out of scope here; the ``legDistanceInMeters`` and
/// ``inboundTrackDegrees`` hints exist so it is not foreclosed.
public struct Waypoint: Sendable, Hashable, Identifiable, Codable {
    /// Route identifier: a named fix (`MERIT`), an oceanic designator
    /// (`5230N02000W`), or a synthetic computed point (`TOC`/`TOD`/`ETP3`).
    public var identifier: String

    /// Disambiguator for repeated identifiers, assigned by ``FlightPlan`` when a
    /// plan is built: the 0-based count of earlier waypoints sharing this
    /// identifier. Three `TOC` rows become occurrences 0, 1, 2.
    ///
    /// This identity is **positional**: inserting a waypoint in a later release
    /// shifts the occurrence of every subsequent same-identifier waypoint. Named
    /// fixes are unique and merge cleanly; repeated synthetic points (`TOC`,
    /// `TOD`, `ETP`) are best-effort only.
    public internal(set) var occurrence: Int

    /// WGS84 geodetic position, or `nil` for an unresolved waypoint.
    public var coordinate: Coordinate?

    /// Cumulative elapsed time from the plan anchor to this waypoint, in seconds.
    /// Absolute time is `anchor + elapsed`.
    public var elapsed: TimeInterval

    /// The vertical state recorded here.
    public var vertical: VerticalState

    /// Great-circle leg distance from the previous waypoint, in metres, if known.
    /// Supplies the summed path length `L` for an ``UnresolvedGap`` bound and is a
    /// dead-reckoning hint; present even on coordinate-less rows.
    public var legDistanceInMeters: Double?

    /// Inbound true track from the previous waypoint, in degrees, if known. A
    /// dead-reckoning hint; unused by ``FlightPlan/state(at:)``.
    public var inboundTrackDegrees: Double?

    /// Whether the leg *into* this waypoint is a published **procedure** (a SID or
    /// STAR) rather than a straight DCT/airway leg. A procedure track is curved, so
    /// its printed track+distance do not describe a great-circle leg: dead reckoning
    /// across it lands its waypoint at ``DerivedConfidence/low``. Set at import from
    /// the OFP airway column (see `OFPProcedureLeg`); `false` for DCT, airways, and
    /// computed points.
    public var inboundLegIsProcedure: Bool

    /// Confidence in this waypoint's coordinate when it was dead-reckoned
    /// (``Provenance/derived``). `.high` for an ordinary straight-leg reckoning that
    /// closed within budget; `.low` when reckoned across a procedure leg or in a run
    /// whose closure exceeded the rounding budget (see ``DerivedConfidence``). Always
    /// `.high` for imported or user-entered coordinates.
    public var derivedConfidence: DerivedConfidence

    /// Per-field provenance (imported / user-entered / derived).
    public var provenance: WaypointProvenance

    /// Stable identity for diffing and merge: the identifier, disambiguated by
    /// ``occurrence`` (`TOC`, `TOC#1`, `TOC#2`).
    public var id: String { occurrence == 0 ? identifier : "\(identifier)#\(occurrence)" }

    /// Whether this waypoint has a coordinate the model can position against.
    public var isResolved: Bool { coordinate != nil }

    public init(
        identifier: String,
        occurrence: Int = 0,
        coordinate: Coordinate? = nil,
        elapsed: TimeInterval,
        vertical: VerticalState,
        legDistanceInMeters: Double? = nil,
        inboundTrackDegrees: Double? = nil,
        inboundLegIsProcedure: Bool = false,
        derivedConfidence: DerivedConfidence = .high,
        provenance: WaypointProvenance = WaypointProvenance()
    ) {
        self.identifier = identifier
        self.occurrence = occurrence
        self.coordinate = coordinate
        self.elapsed = elapsed
        self.vertical = vertical
        self.legDistanceInMeters = legDistanceInMeters
        self.inboundTrackDegrees = inboundTrackDegrees
        self.inboundLegIsProcedure = inboundLegIsProcedure
        self.derivedConfidence = derivedConfidence
        self.provenance = provenance
    }
}
