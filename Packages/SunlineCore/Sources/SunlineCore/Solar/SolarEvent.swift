import Foundation

/// The kind of solar horizon crossing observed along the route.
public enum SolarEventKind: String, Sendable, Codable, CaseIterable {
    case sunrise
    case sunset
}

/// Which elevation-space error term is the largest contributor to an event's
/// uncertainty. All three share the same `dh/dt` divisor, so the largest term in
/// degrees is also the largest in seconds — this names it for a report or UI.
public enum ElevationSource: String, Sendable, Codable, CaseIterable {
    /// Disagreement between the horizon-depression models.
    case depressionModel
    /// The solar-position floor (the ephemeris's own measured elevation error).
    case solarFloor
    /// Position error from an unresolved gap the event falls inside.
    case positionGap
}

/// Why an event's time is not trustworthy, when `SolarEvent/isReliable` is `false`.
///
/// The value is actionable, not just a flag: it says whether the answer can
/// improve. A gap cause resolves when dead reckoning lands a coordinate; a
/// depression-model cause tightens when a calibrated depression model is fitted; a
/// grazing cause is geometry and will never improve.
public enum ReliabilityCause: String, Sendable, Codable {
    /// The crossing is so shallow (`dh/dt` near zero) that a small elevation error
    /// maps to a large time error. Geometry — it does not improve with better data.
    case grazingGeometry
    /// An unresolved-gap position error dominates. Improves once the spanned fix is
    /// resolved (dead reckoning or a user-entered coordinate).
    case unresolvedGap
    /// The depression-model disagreement dominates. Tightens when a calibrated
    /// empirical depression model is fitted against real observations.
    case depressionModelDisagreement
    /// The solar-position floor dominates (rare — it is the smallest term).
    case solarPosition
}

/// The timing of a solar event.
///
/// Two outcomes, both legitimate:
///
/// - ``determined(time:worstCaseSeconds:)`` — the crossing has a meaningful
///   timestamp. `time` is the best estimate (the interval midpoint) and
///   `worstCaseSeconds` is the strict ± half-width around it.
/// - ``indeterminable`` — the solar disc lingers on the horizon for longer than an
///   hour here (`dh/dt` is below the disc-diameter floor), so no timestamp
///   describes the event. This is **not** a failure: the event was detected and
///   everything except a precise time is still reported — kind, position, azimuth,
///   the disc-crossing duration, and the crossing rate. "Detected; the Sun sits on
///   the horizon for over an hour" is a better answer than a fabricated time.
public enum EventTiming: Sendable, Hashable, Codable {
    case determined(time: Date, worstCaseSeconds: Double)
    case indeterminable
}

/// The uncertainty budget for a solar event, kept as separable components rather
/// than one collapsed number.
///
/// Every source is an error in **elevation** (degrees); a timing error is that
/// elevation error divided by `dh/dt` at the crossing, and that divisor is common
/// to all of them. So the three elevation terms are combined *linearly* (they are
/// bounds, not standard deviations — a root-sum-square of bounds is neither a
/// bound nor a confidence interval) and the sum is divided **once** by the rate to
/// reach seconds. The seconds result lives on ``EventTiming`` as `worstCaseSeconds`
/// and is a strict upper bound assuming all three sources conspire; it overstates
/// typical error, most of all through the deliberately adversarial gap term.
public struct EventUncertainty: Sendable, Hashable, Codable {
    /// Half the spread between the depression models at the event altitude, in degrees.
    public var depressionModelHalfWidthDegrees: Double
    /// The solar-position elevation floor, in degrees (the ephemeris's measured max).
    public var solarFloorDegrees: Double
    /// Induced elevation error from an unresolved gap the event falls in, in degrees
    /// (`maxDeviationInNauticalMiles / 60`); zero when the event is on a resolved leg.
    public var positionGapDegrees: Double
    /// The linear sum of the three terms above, in degrees.
    public var totalElevationDegrees: Double
    /// `|dh/dt|` at the crossing — the rate at which the along-path solar elevation
    /// approaches the horizon threshold, in degrees per second. Numerical and
    /// path-inclusive: it carries aircraft motion, not just the Sun's diurnal rate.
    public var crossingRateDegreesPerSecond: Double
    /// The largest of the three elevation terms — the term a report should name.
    public var dominantSource: ElevationSource

    public init(
        depressionModelHalfWidthDegrees: Double,
        solarFloorDegrees: Double,
        positionGapDegrees: Double,
        totalElevationDegrees: Double,
        crossingRateDegreesPerSecond: Double,
        dominantSource: ElevationSource
    ) {
        self.depressionModelHalfWidthDegrees = depressionModelHalfWidthDegrees
        self.solarFloorDegrees = solarFloorDegrees
        self.positionGapDegrees = positionGapDegrees
        self.totalElevationDegrees = totalElevationDegrees
        self.crossingRateDegreesPerSecond = crossingRateDegreesPerSecond
        self.dominantSource = dominantSource
    }
}

/// A sunrise or sunset encountered along the flight.
///
/// The event is reported as an **interval**, not a point: `timing` carries the
/// best-estimate time and its ± bound (or marks the time indeterminable), and the
/// position/altitude/geometry are taken at that best estimate. See ``EventTiming``
/// and ``EventUncertainty`` for the honesty model.
public struct SolarEvent: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID

    /// Whether the Sun is rising above or setting below the horizon threshold.
    public var kind: SolarEventKind

    /// The event's timing — a bounded time, or indeterminable (see ``EventTiming``).
    public var timing: EventTiming

    /// Aircraft position at the best-estimate crossing.
    public var coordinate: Coordinate
    /// Aircraft pressure altitude at the crossing, in metres.
    public var altitudeInMeters: Double

    /// The Sun's azimuth at the crossing, in degrees true, `0..<360`.
    public var solarAzimuth: Double
    /// The aircraft's true track at the crossing, in degrees `0..<360`.
    public var trackDegrees: Double
    /// Bearing to the Sun relative to the aircraft track, in degrees `0..<360`
    /// (0 = dead ahead, 90 = right wing, 180 = astern, 270 = left wing) — the number
    /// the flight crew actually reads.
    public var relativeBearing: Double

    /// Time for the solar disc's full diameter to cross the horizon, in seconds —
    /// first limb contact to last. At a grazing crossing this can run to an hour or
    /// more, which is often the more useful number than a centre time: it answers
    /// "how long will I be looking into this."
    public var discCrossingSeconds: Double

    /// The separable uncertainty budget (elevation terms + rate).
    public var uncertainty: EventUncertainty

    /// Whether the timing is trustworthy: `worstCaseSeconds` is within the
    /// reliability threshold. `false` when the interval exceeds the duration of the
    /// phenomenon itself (see ``reliabilityCause``).
    public var isReliable: Bool
    /// Why the timing is not trustworthy, or `nil` when ``isReliable`` is `true`.
    public var reliabilityCause: ReliabilityCause?

    /// Id of the ``UnresolvedGap`` the crossing falls inside, or `nil` on a leg that
    /// runs directly between two resolved waypoints.
    public var unresolvedGapID: UnresolvedGap.ID?

    /// Whether an unresolved-gap position error is a **material** contributor to this
    /// event's uncertainty — the gap term is the single largest elevation source in
    /// the budget (``EventUncertainty/dominantSource``).
    ///
    /// This gates the "position uncertain on this leg" warning by *magnitude*, not by
    /// the mere presence of an ``unresolvedGapID``. After dead reckoning a route may
    /// still interpolate across a sub-nautical-mile residual gap (e.g. the ~1 nm MANAG
    /// gap the OFP's minute-quantised timing leaves unresolvable): that contributes a
    /// couple of seconds and is dwarfed by the depression term, so warning on it would
    /// be a false alarm that teaches the crew to ignore the warning that matters. The
    /// threshold is the model's own — the gap must outweigh the depression and solar
    /// floor terms — rather than an arbitrary distance.
    public var positionGapIsMaterial: Bool {
        unresolvedGapID != nil && uncertainty.dominantSource == .positionGap
    }

    /// The best-estimate crossing time, or `nil` when the time is indeterminable.
    public var time: Date? {
        if case .determined(let time, _) = timing { return time }
        return nil
    }

    /// The ± timing half-width in seconds, or `nil` when the time is indeterminable.
    public var worstCaseSeconds: Double? {
        if case .determined(_, let seconds) = timing { return seconds }
        return nil
    }

    /// The earliest end of the timing interval, or `nil` when indeterminable.
    public var earliest: Date? {
        guard case .determined(let time, let seconds) = timing else { return nil }
        return time.addingTimeInterval(-seconds)
    }

    /// The latest end of the timing interval, or `nil` when indeterminable.
    public var latest: Date? {
        guard case .determined(let time, let seconds) = timing else { return nil }
        return time.addingTimeInterval(seconds)
    }

    public init(
        id: UUID = UUID(),
        kind: SolarEventKind,
        timing: EventTiming,
        coordinate: Coordinate,
        altitudeInMeters: Double,
        solarAzimuth: Double,
        trackDegrees: Double,
        relativeBearing: Double,
        discCrossingSeconds: Double,
        uncertainty: EventUncertainty,
        isReliable: Bool,
        reliabilityCause: ReliabilityCause? = nil,
        unresolvedGapID: UnresolvedGap.ID? = nil
    ) {
        self.id = id
        self.kind = kind
        self.timing = timing
        self.coordinate = coordinate
        self.altitudeInMeters = altitudeInMeters
        self.solarAzimuth = solarAzimuth
        self.trackDegrees = trackDegrees
        self.relativeBearing = relativeBearing
        self.discCrossingSeconds = discCrossingSeconds
        self.uncertainty = uncertainty
        self.isReliable = isReliable
        self.reliabilityCause = reliabilityCause
        self.unresolvedGapID = unresolvedGapID
    }
}

/// A grazing approach to the horizon that did **not** cross, but came within the
/// combined elevation uncertainty of doing so.
///
/// A flight that skims to within 0.05° of sunset has not had a sunset — but the
/// crew should be told it nearly did, and on which side. Reported separately from
/// ``SolarEvent`` so a near-miss is never mistaken for an event.
public struct SolarNearMiss: Sendable, Hashable, Codable, Identifiable {
    public var id: UUID

    /// Time of closest approach to the threshold.
    public var time: Date
    /// Aircraft position at closest approach.
    public var coordinate: Coordinate
    /// Aircraft pressure altitude at closest approach, in metres.
    public var altitudeInMeters: Double

    /// Signed closest approach of elevation to the threshold, in degrees. Negative
    /// means the Sun stayed below the horizon (a near-miss of a rise — it remained
    /// night); positive means it stayed above (a near-miss of a set — it remained
    /// day). Its magnitude is always `≤ elevationUncertaintyDegrees`.
    public var closestApproachDegrees: Double
    /// The combined elevation-uncertainty budget at this point, in degrees
    /// (dip half-width + solar floor + gap). The approach fell within this band.
    public var elevationUncertaintyDegrees: Double

    /// The Sun's azimuth at closest approach, in degrees true, `0..<360`.
    public var solarAzimuth: Double
    /// The aircraft's true track at closest approach, in degrees `0..<360`.
    public var trackDegrees: Double
    /// Bearing to the Sun relative to the aircraft track at closest approach.
    public var relativeBearing: Double

    /// Id of the ``UnresolvedGap`` this point falls inside, or `nil`.
    public var unresolvedGapID: UnresolvedGap.ID?

    public init(
        id: UUID = UUID(),
        time: Date,
        coordinate: Coordinate,
        altitudeInMeters: Double,
        closestApproachDegrees: Double,
        elevationUncertaintyDegrees: Double,
        solarAzimuth: Double,
        trackDegrees: Double,
        relativeBearing: Double,
        unresolvedGapID: UnresolvedGap.ID? = nil
    ) {
        self.id = id
        self.time = time
        self.coordinate = coordinate
        self.altitudeInMeters = altitudeInMeters
        self.closestApproachDegrees = closestApproachDegrees
        self.elevationUncertaintyDegrees = elevationUncertaintyDegrees
        self.solarAzimuth = solarAzimuth
        self.trackDegrees = trackDegrees
        self.relativeBearing = relativeBearing
        self.unresolvedGapID = unresolvedGapID
    }
}

/// One point of the along-flight scan the finder ran to detect events: the value
/// of `elevation − threshold` at a grid instant, with the aircraft altitude and the
/// unresolved-gap membership at that instant.
///
/// This is the *same* sampled function whose sign changes the finder turns into
/// events (see ``SolarEventFinder``). It is exposed deliberately, not leaked: a
/// consumer that wants to shade the flight's day/night shape, or show which stretches
/// are interpolated across an unresolved gap, needs exactly this curve, and
/// recomputing it independently would risk disagreeing with the reported events. By
/// construction it cannot: a strict sign change between two consecutive samples is
/// precisely what the finder emits as a crossing, so the profile's sign changes and
/// ``SolarEventReport/events`` are the same set of zeros in the same order.
public struct SolarProfileSample: Sendable, Hashable, Codable {
    /// The absolute instant this sample was taken (UTC).
    public var time: Date
    /// `elevation − threshold` at `time`, in degrees. Positive is day (the Sun is
    /// above the altitude-corrected horizon), negative is night; a change of sign
    /// between two consecutive samples brackets a sunrise (rising) or sunset
    /// (falling).
    public var elevationMinusThresholdDegrees: Double
    /// Aircraft pressure altitude at `time`, in metres.
    public var altitudeInMeters: Double
    /// Id of the ``UnresolvedGap`` this instant falls inside, or `nil` on a leg that
    /// runs directly between two resolved waypoints — so a consumer can mark the
    /// interpolated stretches distinctly.
    public var unresolvedGapID: UnresolvedGap.ID?

    public init(
        time: Date,
        elevationMinusThresholdDegrees: Double,
        altitudeInMeters: Double,
        unresolvedGapID: UnresolvedGap.ID? = nil
    ) {
        self.time = time
        self.elevationMinusThresholdDegrees = elevationMinusThresholdDegrees
        self.altitudeInMeters = altitudeInMeters
        self.unresolvedGapID = unresolvedGapID
    }
}

/// The full result of scanning a flight for solar events: the crossings that
/// happened, the grazing approaches that nearly did, and the sampled elevation
/// profile the scan was built from.
///
/// Either event list may be empty, and both empty is a normal answer (polar
/// day/night, or a westbound flight outrunning the terminator). Multiple events on
/// one flight are equally normal — this makes no assumption of one sunrise and one
/// sunset.
public struct SolarEventReport: Sendable, Hashable, Codable {
    /// Crossings, in route (time) order.
    public var events: [SolarEvent]
    /// Grazing near-misses, in route (time) order.
    public var nearMisses: [SolarNearMiss]
    /// The along-flight scan of `elevation − threshold`, in time order — the curve the
    /// events were found in. See ``SolarProfileSample``. Empty only when the flight
    /// window was too short to sample.
    public var profile: [SolarProfileSample]

    public init(
        events: [SolarEvent],
        nearMisses: [SolarNearMiss],
        profile: [SolarProfileSample] = []
    ) {
        self.events = events
        self.nearMisses = nearMisses
        self.profile = profile
    }
}
