import Foundation

/// An ordered flight plan: waypoints plus a single absolute anchor.
///
/// The plan stores each waypoint's **cumulative elapsed** time from the anchor,
/// never an absolute date. Absolute time at a waypoint is `anchor + elapsed`, so
/// re-anchoring — a routine departure-delay adjustment — is a single O(1) field
/// change that shifts every event time by exactly that interval and leaves every
/// position-versus-elapsed relationship untouched (see ``reAnchored(to:)``).
///
/// ## Interpolation
///
/// ``state(at:)`` returns the interpolated aircraft state, or `nil` strictly
/// outside `[startTime, endTime]` (both ends inclusive). The rules, all anchored
/// so error cannot accumulate across legs:
///
/// - **Position** runs along the great circle between the flanking *resolved*
///   waypoints (those with a coordinate). Within a leg the position is the
///   fraction of elapsed time mapped to the same fraction of great-circle
///   distance — constant ground speed. Unresolved waypoints contribute their time
///   and leg distance but nothing positional; the resulting approximation is
///   bounded by an ``UnresolvedGap``.
/// - **Altitude** is linear in time between the flanking *known-level* waypoints
///   (`.ground`/`.level`), interpolated *through* `.climbing`/`.descending`
///   segments, which carry no level. Outside the known-level span the nearest
///   known level is held.
/// - **Track** is the great-circle track at the current fraction of the leg.
///
/// Derived quantities (position, altitude, track, gap bounds) are computed on
/// demand from the current waypoints and are never settable.
public struct FlightPlan: Sendable, Hashable, Codable {
    /// Optional route identifier, e.g. a flight number.
    public var name: String?

    /// The absolute reference instant. Waypoint times are `anchor + elapsed`.
    /// Mutating this is the whole of re-anchoring: geometry is unaffected.
    public var anchor: Date

    /// The waypoints, normalized: occurrences assigned, elapsed non-decreasing.
    public private(set) var waypoints: [Waypoint]

    /// Builds and validates a plan. See ``FlightPlanError`` for the rules.
    public init(name: String? = nil, anchor: Date, waypoints: [Waypoint]) throws {
        self.name = name
        self.anchor = anchor
        self.waypoints = try Self.normalizedAndValidated(waypoints)
    }

    // MARK: - Endpoints and window

    /// The first waypoint (always resolved).
    public var departure: Waypoint? { waypoints.first }
    /// The last waypoint (always resolved).
    public var arrival: Waypoint? { waypoints.last }

    /// Absolute time of the first waypoint — the start of the flight window.
    public var startTime: Date { anchor.addingTimeInterval(waypoints.first!.elapsed) }
    /// Absolute time of the last waypoint — the end of the flight window.
    public var endTime: Date { anchor.addingTimeInterval(waypoints.last!.elapsed) }

    // MARK: - Re-anchoring

    /// A copy anchored at `newAnchor`. O(1); no revalidation — geometry is unchanged.
    public func reAnchored(to newAnchor: Date) -> FlightPlan {
        var copy = self
        copy.anchor = newAnchor
        return copy
    }

    /// A copy with the anchor shifted by `delta` (e.g. a departure delay).
    public func reAnchored(by delta: TimeInterval) -> FlightPlan {
        reAnchored(to: anchor.addingTimeInterval(delta))
    }

    // MARK: - Editing (through validation)

    /// A new, re-validated plan with the waypoint identified by `id` replaced.
    /// Editing goes through validation, never around it — the same reason derived
    /// values are not settable. Occurrences are reassigned, so `id` refers to the
    /// current plan's identity scheme.
    ///
    /// - Throws: ``FlightPlanError/waypointNotFound(id:)`` if `id` is absent, or any
    ///   validation error the edit would introduce.
    public func replacingWaypoint(id: Waypoint.ID, with newWaypoint: Waypoint) throws -> FlightPlan
    {
        guard let index = waypoints.firstIndex(where: { $0.id == id }) else {
            throw FlightPlanError.waypointNotFound(id: id)
        }
        var updated = waypoints
        updated[index] = newWaypoint
        return try FlightPlan(name: name, anchor: anchor, waypoints: updated)
    }

    /// The elapsed-time window a waypoint may be moved into without breaking the
    /// plan's ordering rules — the single source of truth an editor uses both to
    /// clamp a stepper and to phrase "must be between …" *before* an edit is
    /// rejected. Recomputed from the current neighbours, never stored.
    ///
    /// Two rules bound the window, and they close differently:
    ///
    /// - **Monotonicity** (elapsed non-decreasing) makes each immediate neighbour an
    ///   *inclusive* bound: the waypoint may share a neighbour's time.
    /// - The **zero-duration guard** forbids two consecutive *resolved* waypoints from
    ///   sharing a time (that is an infinite-ground-speed leg). So when the candidate
    ///   is resolved and the nearest resolved neighbour sits exactly on the monotonic
    ///   bound, that side becomes *exclusive*.
    ///
    /// A `nil` bound is unbounded on that side (a terminal has no neighbour there).
    /// `resolved` is the candidate's resolution *after* the edit — coordinate edits can
    /// flip it — so an editor that is also setting a coordinate passes the new state.
    public struct ElapsedBounds: Sendable, Hashable {
        /// Lower limit in seconds, or `nil` if unbounded below (the departure terminal).
        public var lower: TimeInterval?
        /// Whether `lower` itself is permitted (monotonic) or excluded (resolved tie).
        public var lowerInclusive: Bool
        /// Upper limit in seconds, or `nil` if unbounded above (the arrival terminal).
        public var upper: TimeInterval?
        /// Whether `upper` itself is permitted (monotonic) or excluded (resolved tie).
        public var upperInclusive: Bool

        public init(
            lower: TimeInterval?, lowerInclusive: Bool, upper: TimeInterval?, upperInclusive: Bool
        ) {
            self.lower = lower
            self.lowerInclusive = lowerInclusive
            self.upper = upper
            self.upperInclusive = upperInclusive
        }

        /// Whether `elapsed` satisfies both bounds, honouring each side's inclusivity.
        public func contains(_ elapsed: TimeInterval) -> Bool {
            if let lower { if lowerInclusive ? elapsed < lower : elapsed <= lower { return false } }
            if let upper { if upperInclusive ? elapsed > upper : elapsed >= upper { return false } }
            return true
        }
    }

    /// The ``ElapsedBounds`` for the waypoint identified by `id`, or `nil` if `id` is
    /// absent. `resolved` is whether the candidate will carry a coordinate after the
    /// edit (defaults to the waypoint's current resolution).
    public func permittedElapsedBounds(forWaypointID id: Waypoint.ID, resolved: Bool? = nil)
        -> ElapsedBounds?
    {
        guard let index = waypoints.firstIndex(where: { $0.id == id }) else { return nil }
        let candidateResolved = resolved ?? waypoints[index].isResolved

        let lowerNeighbor = index > 0 ? waypoints[index - 1].elapsed : nil
        let upperNeighbor =
            index < waypoints.count - 1 ? waypoints[index + 1].elapsed : nil

        // Nearest resolved neighbour on each side (its time is where a resolved tie
        // would bite). It never sits past the immediate neighbour, so equality with
        // that neighbour is exactly the case the zero-duration guard forbids.
        let resolvedBefore = waypoints[..<index].last(where: { $0.isResolved })?.elapsed
        let resolvedAfter = waypoints[(index + 1)...].first(where: { $0.isResolved })?.elapsed

        let lowerInclusive =
            !(candidateResolved && resolvedBefore != nil
            && resolvedBefore == lowerNeighbor)
        let upperInclusive =
            !(candidateResolved && resolvedAfter != nil
            && resolvedAfter == upperNeighbor)

        return ElapsedBounds(
            lower: lowerNeighbor, lowerInclusive: lowerInclusive,
            upper: upperNeighbor, upperInclusive: upperInclusive)
    }

    /// A copy with every waypoint *after* `id` moved in elapsed time by `delta` — the
    /// "the whole rest of the flight ran late by the same amount" edit. Each waypoint
    /// is moved through the validating ``replacingWaypoint(id:with:)`` and marked
    /// ``Provenance/userEntered`` on its elapsed field; the edited waypoint at `id`
    /// itself is left untouched (its own new time was already committed separately).
    ///
    /// **Order matters.** Applied as a sequence of single edits, a positive shift must
    /// run from the *last* waypoint backwards — moving waypoint *k* forward before
    /// *k+1* has moved would transiently tie or overtake it and be rejected — and a
    /// negative shift from the *first* forwards, for the mirror reason. This method
    /// picks the safe direction from the sign of `delta`.
    ///
    /// - Throws: ``FlightPlanError/waypointNotFound(id:)`` if `id` is absent, or any
    ///   validation error a shifted time would introduce (e.g. running a later fix past
    ///   the arrival is impossible here since all move together, but a caller-supplied
    ///   inconsistency surfaces rather than being swallowed).
    public func shiftingElapsed(afterWaypointID id: Waypoint.ID, by delta: TimeInterval) throws
        -> FlightPlan
    {
        guard let anchorIndex = waypoints.firstIndex(where: { $0.id == id }) else {
            throw FlightPlanError.waypointNotFound(id: id)
        }
        guard delta != 0 else { return self }

        let laterIDs = waypoints[(anchorIndex + 1)...].map(\.id)
        // Positive: last → first (into space the following waypoint already vacated).
        // Negative: first → last (mirror). Zero handled above.
        let order = delta > 0 ? Array(laterIDs.reversed()) : laterIDs

        var plan = self
        for waypointID in order {
            guard var moved = plan.waypoints.first(where: { $0.id == waypointID }) else { continue }
            moved.elapsed += delta
            moved.provenance.elapsed = .userEntered
            plan = try plan.replacingWaypoint(id: waypointID, with: moved)
        }
        return plan
    }

    // MARK: - Unresolved gaps (derived source of truth)

    /// One ``UnresolvedGap`` per position leg that spans at least one unresolved
    /// waypoint, in route order. Recomputed from the current waypoints, never
    /// stored, so a resolved coordinate or an edited time is reflected at once.
    public func unresolvedGaps() -> [UnresolvedGap] { unresolvedGaps(using: SphericalGeodesy()) }

    /// ``unresolvedGaps()`` computed with an explicit geodesy (which supplies `D`).
    public func unresolvedGaps(using geodesy: some Geodesy) -> [UnresolvedGap] {
        legs(using: geodesy).compactMap(\.gap)
    }

    /// The gap a ``FlightState`` falls inside, or `nil` between resolved points.
    public func unresolvedGap(for state: FlightState) -> UnresolvedGap? {
        unresolvedGap(for: state, using: SphericalGeodesy())
    }

    /// ``unresolvedGap(for:)`` with an explicit geodesy.
    public func unresolvedGap(for state: FlightState, using geodesy: some Geodesy) -> UnresolvedGap?
    {
        guard let id = state.unresolvedGapID else { return nil }
        return unresolvedGaps(using: geodesy).first { $0.id == id }
    }

    // MARK: - State

    /// The interpolated aircraft state at `date`, or `nil` strictly outside the
    /// flight window `[startTime, endTime]` (both ends inclusive).
    public func state(at date: Date) -> FlightState? {
        state(at: date, using: SphericalGeodesy())
    }

    /// ``state(at:)`` computed with an explicit geodesy.
    public func state(at date: Date, using geodesy: some Geodesy) -> FlightState? {
        let elapsed = date.timeIntervalSince(anchor)
        guard let first = waypoints.first, let last = waypoints.last,
            elapsed >= first.elapsed, elapsed <= last.elapsed
        else { return nil }

        let legs = legs(using: geodesy)
        // Legs are contiguous, indexed by resolved anchors with strictly
        // increasing elapsed. Pick the leg whose start is the greatest ≤ elapsed;
        // at a shared boundary that is the outgoing leg (fraction 0 = that anchor),
        // and at the very end it is the final leg (fraction 1 = the last anchor).
        var leg = legs[0]
        for candidate in legs where candidate.start.elapsed <= elapsed { leg = candidate }

        let span = leg.end.elapsed - leg.start.elapsed
        let fraction = (elapsed - leg.start.elapsed) / span
        let coordinate = geodesy.interpolate(
            from: leg.start.coordinate!, to: leg.end.coordinate!, fraction: fraction)
        let track = geodesy.track(
            from: leg.start.coordinate!, to: leg.end.coordinate!, fraction: fraction)

        return FlightState(
            time: date,
            coordinate: coordinate,
            altitudeInMeters: altitudeInMeters(atElapsed: elapsed),
            trackDegrees: track,
            unresolvedGapID: leg.gap?.id
        )
    }

    // MARK: - Codable (through the validating initializer)

    private enum CodingKeys: String, CodingKey { case name, anchor, waypoints }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        try self.init(
            name: try container.decodeIfPresent(String.self, forKey: .name),
            anchor: try container.decode(Date.self, forKey: .anchor),
            waypoints: try container.decode([Waypoint].self, forKey: .waypoints)
        )
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encode(anchor, forKey: .anchor)
        try container.encode(waypoints, forKey: .waypoints)
    }

    // MARK: - Private

    /// A position leg between two consecutive resolved waypoints. Endpoints are
    /// guaranteed distinct (the zero-length guard), so `Geo` never sees coincident
    /// endpoints. `gap` is non-nil iff the leg spans ≥1 unresolved waypoint.
    private struct Leg {
        let start: Waypoint
        let end: Waypoint
        let gap: UnresolvedGap?
    }

    /// Below this leg length (metres) the endpoints are treated as coincident.
    /// Comfortably above `Geo`'s ~6 µm degeneracy threshold and far below any real
    /// spacing between distinct fixes, so it catches duplicates without false hits.
    private static let zeroLengthLegThresholdMeters = 1e-3

    private func legs(using geodesy: some Geodesy) -> [Leg] {
        let resolvedIndices = waypoints.indices.filter { waypoints[$0].isResolved }
        var result: [Leg] = []
        result.reserveCapacity(resolvedIndices.count - 1)
        for k in 1..<resolvedIndices.count {
            let startIndex = resolvedIndices[k - 1]
            let endIndex = resolvedIndices[k]
            let start = waypoints[startIndex]
            let end = waypoints[endIndex]
            // Everything strictly between two consecutive resolved indices is
            // unresolved by construction.
            let spanned = waypoints[(startIndex + 1)..<endIndex]
            var gap: UnresolvedGap?
            if !spanned.isEmpty {
                // L = summed leg distances from the first hop after `start` through
                // the hop into `end`; D = direct great-circle distance.
                let pathLength = waypoints[(startIndex + 1)...endIndex]
                    .reduce(0.0) { $0 + ($1.legDistanceInMeters ?? 0.0) }
                let direct = geodesy.distance(from: start.coordinate!, to: end.coordinate!)
                gap = UnresolvedGap(
                    fromID: start.id,
                    toID: end.id,
                    fromIdentifier: start.identifier,
                    toIdentifier: end.identifier,
                    spannedIdentifiers: spanned.map(\.identifier),
                    pathLengthInMeters: pathLength,
                    directDistanceInMeters: direct
                )
            }
            result.append(Leg(start: start, end: end, gap: gap))
        }
        return result
    }

    /// Altitude at `elapsed`: linear in time between the flanking known-level
    /// waypoints, holding the nearest known level outside their span.
    private func altitudeInMeters(atElapsed elapsed: TimeInterval) -> Double {
        let anchors = waypoints.compactMap { waypoint -> (time: TimeInterval, altitude: Double)? in
            guard let altitude = waypoint.vertical.knownAltitudeInMeters else { return nil }
            return (waypoint.elapsed, altitude)
        }
        // Non-empty by validation, and ordered by the plan's non-decreasing time.
        if elapsed <= anchors.first!.time { return anchors.first!.altitude }
        if elapsed >= anchors.last!.time { return anchors.last!.altitude }
        var low = anchors.first!
        for anchor in anchors where anchor.time <= elapsed { low = anchor }
        var high = anchors.last!
        for anchor in anchors.reversed() where anchor.time >= elapsed { high = anchor }
        // Exactly on an anchor: no interpolation (also avoids a 0/0).
        guard high.time > low.time else { return low.altitude }
        let fraction = (elapsed - low.time) / (high.time - low.time)
        return low.altitude + (high.altitude - low.altitude) * fraction
    }

    private static func normalizedAndValidated(_ input: [Waypoint]) throws -> [Waypoint] {
        guard input.count >= 2 else {
            throw FlightPlanError.tooFewWaypoints(count: input.count)
        }

        // Assign occurrences by scan, so identity is unique and stable.
        var seen: [String: Int] = [:]
        var waypoints = input
        for index in waypoints.indices {
            let identifier = waypoints[index].identifier
            let occurrence = seen[identifier, default: 0]
            waypoints[index].occurrence = occurrence
            seen[identifier] = occurrence + 1
        }

        // Elapsed non-decreasing.
        for index in 1..<waypoints.count
        where waypoints[index].elapsed < waypoints[index - 1].elapsed {
            throw FlightPlanError.elapsedDecreased(
                atIndex: index,
                previous: waypoints[index - 1].elapsed,
                found: waypoints[index].elapsed
            )
        }

        // Terminals must be resolved.
        guard waypoints.first!.isResolved else {
            throw FlightPlanError.unresolvedTerminal(.departure)
        }
        guard waypoints.last!.isResolved else {
            throw FlightPlanError.unresolvedTerminal(.arrival)
        }

        // At least two resolved waypoints overall.
        let resolvedIndices = waypoints.indices.filter { waypoints[$0].isResolved }
        guard resolvedIndices.count >= 2 else {
            throw FlightPlanError.tooFewResolvedWaypoints(count: resolvedIndices.count)
        }

        // Zero-length / zero-duration guard on consecutive resolved endpoints, so
        // no coincident-endpoint leg ever reaches `Geo`.
        let geodesy = SphericalGeodesy()
        for k in 1..<resolvedIndices.count {
            let startIndex = resolvedIndices[k - 1]
            let endIndex = resolvedIndices[k]
            let distance = geodesy.distance(
                from: waypoints[startIndex].coordinate!, to: waypoints[endIndex].coordinate!)
            if distance < zeroLengthLegThresholdMeters {
                throw FlightPlanError.zeroLengthLeg(atIndex: endIndex)
            }
            if waypoints[endIndex].elapsed == waypoints[startIndex].elapsed {
                throw FlightPlanError.zeroDurationBetweenDistinctCoordinates(atIndex: endIndex)
            }
        }

        // At least one known-altitude anchor to interpolate against.
        guard waypoints.contains(where: { $0.vertical.hasKnownAltitude }) else {
            throw FlightPlanError.noKnownAltitude
        }

        return waypoints
    }
}
