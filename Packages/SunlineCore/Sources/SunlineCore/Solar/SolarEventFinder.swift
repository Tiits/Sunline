import Foundation

/// Finds the sunrises and sunsets along a flight plan, with honest uncertainty.
///
/// This is the module that composes Solar, Geo and FlightPlan. For each instant it
/// asks whether the Sun's geometric elevation has crossed the altitude-corrected
/// horizon threshold
///
///     threshold(t) = -( depression(altitude(t)) + semiDiameter(t) )
///
/// where `semiDiameter` comes from ``SolarEphemeris`` and `depression` is the
/// uncertain term — horizon dip plus horizontal refraction as one quantity — supplied
/// by the injected ``HorizonDepressionModel``s. The finder samples `elevation −
/// threshold` along the flight, detects sign changes (true crossings) and grazing
/// local minima (near-misses), and refines each by bisection.
///
/// ## Uncertainty
///
/// Every error source is an error in **elevation**; the timing error is that
/// elevation error divided by `dh/dt` at the crossing, and that divisor is shared.
/// So the finder sums the three elevation terms — depression-model disagreement, the
/// solar floor, and any unresolved-gap position error — linearly (they are bounds, not
/// standard deviations) and divides once by the numerically measured, path-inclusive
/// rate. When the rate is so shallow that the solar disc takes over an hour to clear
/// the horizon, the time is reported as indeterminable rather than as a number. See
/// ``EventUncertainty`` and ``EventTiming``.
///
/// The Sun is injected through ``SolarPositionCalculator`` so crossing detection and
/// bisection can be exercised against a controllable fake Sun, independently of the
/// real astronomy.
public struct SolarEventFinder<Calculator: SolarPositionCalculator>: Sendable {

    /// Tuning for the scan. The defaults are the documented, justified choices.
    public struct Configuration: Sendable, Hashable {
        /// Spacing of the elevation-minus-threshold sample grid, in seconds.
        ///
        /// 30 s is comfortably fine: the crossings at risk of being stepped over are
        /// the *steep* ones (high latitude-independent rate, low latitude), and those
        /// cross unambiguously so bisection catches them; the shallow grazes this
        /// module cares about move slowly, so their extrema are wide in time and easy
        /// to bracket. Detected brackets are then bisected to sub-second and near-miss
        /// extrema are locally polished, so the grid is not the final resolution.
        public var sampleStep: TimeInterval

        /// The solar-position elevation floor, in degrees — the ephemeris's own
        /// measured worst-case elevation error (0.0160° against Skyfield/DE421).
        public var solarElevationFloorDegrees: Double

        /// The ± timing bound, in seconds, beyond which an event is flagged
        /// unreliable rather than reported as a crisp time.
        ///
        /// Default 300 s, derived rather than chosen: the solar disc itself takes
        /// ≈ angularDiameter / 0.157°·min⁻¹ ≈ 3.4 min to cross at a typical
        /// mid-latitude rate (longer at high latitude), so once the uncertainty
        /// exceeds the duration of the phenomenon a timestamp has stopped describing
        /// anything real. 300 s is the round figure just above that floor. Larger
        /// values (10–15 min) exceed several legs of a transatlantic flight and can't
        /// support the decisions this is for, and the miss-costs are asymmetric:
        /// flagging a good event loses a little information; reporting a bad one crisp
        /// loses trust.
        public var reliabilityThresholdSeconds: Double

        /// Whether to detect and report grazing near-misses.
        public var detectsNearMisses: Bool

        public init(
            sampleStep: TimeInterval = 30,
            solarElevationFloorDegrees: Double = 0.016,
            reliabilityThresholdSeconds: Double = 300,
            detectsNearMisses: Bool = true
        ) {
            self.sampleStep = sampleStep
            self.solarElevationFloorDegrees = solarElevationFloorDegrees
            self.reliabilityThresholdSeconds = reliabilityThresholdSeconds
            self.detectsNearMisses = detectsNearMisses
        }
    }

    /// The Sun (real astronomy, or an injected fake).
    public let calculator: Calculator
    /// The depression models whose disagreement bounds the answer. At least one; the
    /// two standard models by default.
    public let depressionModels: [any HorizonDepressionModel]
    /// Scan tuning.
    public let configuration: Configuration

    private let geodesy = SphericalGeodesy()

    /// A typical mid-latitude rate of solar-elevation change at the horizon,
    /// 0.157°/min. Used only to attribute unreliability: if the elevation error
    /// alone would exceed the threshold at this reference rate, the cause is that
    /// elevation term; otherwise the shallow actual rate (grazing geometry) is.
    private static var referenceMidLatitudeRateDegreesPerSecond: Double { 0.157 / 60.0 }

    public init(
        calculator: Calculator,
        depressionModels: [any HorizonDepressionModel] = [
            GeometricHorizonDepression(), RefractedHorizonDepression(),
        ],
        configuration: Configuration = .init()
    ) {
        self.calculator = calculator
        self.depressionModels =
            depressionModels.isEmpty
            ? [GeometricHorizonDepression(), RefractedHorizonDepression()] : depressionModels
        self.configuration = configuration
    }

    // MARK: - Public API

    /// The events and near-misses found along `plan`, plus the sampled elevation
    /// profile they were found in (see ``SolarProfileSample``).
    public func report(for plan: FlightPlan) -> SolarEventReport {
        let samples = gridSamples(for: plan)
        // The profile is the same scan the events come from, so shading driven by it
        // and the event markers cannot disagree.
        let profile = samples.map {
            SolarProfileSample(
                time: $0.date,
                elevationMinusThresholdDegrees: $0.g,
                altitudeInMeters: $0.altitudeInMeters,
                unresolvedGapID: $0.unresolvedGapID)
        }
        guard samples.count >= 2 else {
            return SolarEventReport(events: [], nearMisses: [], profile: profile)
        }

        var events: [SolarEvent] = []
        var nearMisses: [SolarNearMiss] = []

        for index in 0..<(samples.count - 1) {
            let low = samples[index]
            let high = samples[index + 1]
            guard low.g * high.g < 0 else { continue }
            // g rising through zero (below → above the threshold) is the Sun coming
            // up: a sunrise. Falling through zero is a sunset.
            let kind: SolarEventKind = low.g < high.g ? .sunrise : .sunset
            let bracketSlope = (high.g - low.g) / high.date.timeIntervalSince(low.date)
            if let event = makeEvent(
                plan: plan, kind: kind, low: low.date, high: high.date, bracketSlope: bracketSlope)
            {
                events.append(event)
            }
        }

        if configuration.detectsNearMisses {
            for index in 1..<(samples.count - 1) {
                let previous = samples[index - 1]
                let center = samples[index]
                let next = samples[index + 1]
                // A local minimum of |g| with no sign change on either side: a
                // candidate grazing approach that did not cross.
                let noCrossing = previous.g * center.g > 0 && center.g * next.g > 0
                guard noCrossing,
                    abs(center.g) <= abs(previous.g), abs(center.g) <= abs(next.g)
                else { continue }
                if let nearMiss = makeNearMiss(
                    plan: plan, low: previous.date, center: center.date, high: next.date)
                {
                    nearMisses.append(nearMiss)
                }
            }
        }

        return SolarEventReport(events: events, nearMisses: nearMisses, profile: profile)
    }

    /// The events found along `plan` (the crossings only). Convenience matching the
    /// module's headline query; near-misses come from ``report(for:)``.
    public func solarEvents(for plan: FlightPlan) -> [SolarEvent] {
        report(for: plan).events
    }

    /// The grazing near-misses found along `plan`.
    public func nearMisses(for plan: FlightPlan) -> [SolarNearMiss] {
        report(for: plan).nearMisses
    }

    // MARK: - Sampling

    /// One evaluation of the flight-plus-Sun geometry at an instant.
    private struct Sample {
        let date: Date
        let coordinate: Coordinate
        let altitudeInMeters: Double
        let trackDegrees: Double
        let unresolvedGapID: UnresolvedGap.ID?
        let elevation: Double
        let azimuth: Double
        let minDepression: Double
        let maxDepression: Double
        let semiDiameter: Double
        /// `elevation − threshold`, the function whose zeros are the events.
        let g: Double
    }

    /// Evaluate the geometry at `date`, or `nil` outside the flight window.
    private func sample(_ plan: FlightPlan, at date: Date) -> Sample? {
        guard let state = plan.state(at: date, using: geodesy) else { return nil }
        let sun = calculator.geometricPosition(at: state.coordinate, date: date)

        var minDepression = Double.greatestFiniteMagnitude
        var maxDepression = -Double.greatestFiniteMagnitude
        for model in depressionModels {
            let depression = model.depressionDegrees(altitudeInMeters: state.altitudeInMeters)
            minDepression = min(minDepression, depression)
            maxDepression = max(maxDepression, depression)
        }

        let semiDiameter = SolarEphemeris.semiDiameter(on: date)
        // The depression already carries the horizontal refraction (common to both
        // models, so it shifts the threshold without widening the interval between
        // them); only the semi-diameter is added here.
        let nominalDepression = (minDepression + maxDepression) / 2.0
        let threshold = -(nominalDepression + semiDiameter)

        return Sample(
            date: date,
            coordinate: state.coordinate,
            altitudeInMeters: state.altitudeInMeters,
            trackDegrees: state.trackDegrees,
            unresolvedGapID: state.unresolvedGapID,
            elevation: sun.altitude,
            azimuth: sun.azimuth,
            minDepression: minDepression,
            maxDepression: maxDepression,
            semiDiameter: semiDiameter,
            g: sun.altitude - threshold
        )
    }

    /// The sample grid across the whole flight window, endpoints included.
    private func gridSamples(for plan: FlightPlan) -> [Sample] {
        let start = plan.startTime
        let end = plan.endTime
        let step = max(1.0, configuration.sampleStep)
        var dates: [Date] = []
        var date = start
        while date < end {
            dates.append(date)
            date = date.addingTimeInterval(step)
        }
        dates.append(end)
        return dates.compactMap { sample(plan, at: $0) }
    }

    // MARK: - Event construction

    private func makeEvent(
        plan: FlightPlan, kind: SolarEventKind, low: Date, high: Date, bracketSlope: Double
    ) -> SolarEvent? {
        let crossing = bisectCrossing(plan, low, high)
        guard let sample = sample(plan, at: crossing),
            let state = plan.state(at: crossing, using: geodesy)
        else { return nil }

        let rate = crossingRate(plan, at: crossing, fallback: bracketSlope)

        let depressionHalfWidth = (sample.maxDepression - sample.minDepression) / 2.0
        let floor = configuration.solarElevationFloorDegrees
        let gapDegrees = gapElevationDegrees(plan: plan, state: state)
        let totalElevation = depressionHalfWidth + floor + gapDegrees
        let dominant = dominantSource(
            depression: depressionHalfWidth, floor: floor, gap: gapDegrees)

        // Disc-diameter floor: if the Sun's full disc takes longer than an hour to
        // cross, no timestamp describes the event. Derived per-instant from the
        // ephemeris — no magic constant.
        let diameterDegrees = SolarEphemeris.angularDiameter(on: crossing)
        let discCrossingSeconds = diameterDegrees / rate
        let indeterminable = discCrossingSeconds > 3600.0

        let timing: EventTiming
        let isReliable: Bool
        let cause: ReliabilityCause?
        if indeterminable {
            timing = .indeterminable
            isReliable = false
            cause = .grazingGeometry
        } else {
            let worstCaseSeconds = totalElevation / rate
            timing = .determined(time: crossing, worstCaseSeconds: worstCaseSeconds)
            isReliable = worstCaseSeconds <= configuration.reliabilityThresholdSeconds
            cause =
                isReliable
                ? nil
                : reliabilityCause(totalElevation: totalElevation, dominant: dominant)
        }

        let uncertainty = EventUncertainty(
            depressionModelHalfWidthDegrees: depressionHalfWidth,
            solarFloorDegrees: floor,
            positionGapDegrees: gapDegrees,
            totalElevationDegrees: totalElevation,
            crossingRateDegreesPerSecond: rate,
            dominantSource: dominant)

        return SolarEvent(
            id: eventID(plan: plan, kind: kind, crossing: crossing),
            kind: kind,
            timing: timing,
            coordinate: state.coordinate,
            altitudeInMeters: state.altitudeInMeters,
            solarAzimuth: sample.azimuth,
            trackDegrees: state.trackDegrees,
            relativeBearing: normalizedDegrees(sample.azimuth - state.trackDegrees),
            discCrossingSeconds: discCrossingSeconds,
            uncertainty: uncertainty,
            isReliable: isReliable,
            reliabilityCause: cause,
            unresolvedGapID: state.unresolvedGapID)
    }

    private func makeNearMiss(
        plan: FlightPlan, low: Date, center: Date, high: Date
    ) -> SolarNearMiss? {
        let closest = minimizeAbsG(plan, low, high, guess: center)
        guard let sample = sample(plan, at: closest),
            let state = plan.state(at: closest, using: geodesy)
        else { return nil }

        let depressionHalfWidth = (sample.maxDepression - sample.minDepression) / 2.0
        let floor = configuration.solarElevationFloorDegrees
        let gapDegrees = gapElevationDegrees(plan: plan, state: state)
        let elevationUncertainty = depressionHalfWidth + floor + gapDegrees

        // Only a near-miss if the closest approach fell within the combined
        // elevation uncertainty — otherwise the Sun simply stayed well clear.
        guard abs(sample.g) <= elevationUncertainty else { return nil }

        return SolarNearMiss(
            id: nearMissID(plan: plan, closest: closest),
            time: closest,
            coordinate: state.coordinate,
            altitudeInMeters: state.altitudeInMeters,
            closestApproachDegrees: sample.g,
            elevationUncertaintyDegrees: elevationUncertainty,
            solarAzimuth: sample.azimuth,
            trackDegrees: state.trackDegrees,
            relativeBearing: normalizedDegrees(sample.azimuth - state.trackDegrees),
            unresolvedGapID: state.unresolvedGapID)
    }

    // MARK: - Deterministic identity

    /// A content-derived, stable id for a crossing: the same flight recomputed at the
    /// same anchor yields the same id, so a saved observation stays bound to its event
    /// across reloads (see ``StableIdentifier``). Kind and crossing time distinguish
    /// events within one flight; ``planIdentity(_:)`` distinguishes them across flights.
    private func eventID(plan: FlightPlan, kind: SolarEventKind, crossing: Date) -> UUID {
        let millis = StableIdentifier.milliseconds(crossing)
        return StableIdentifier.uuid(
            from: "event|\(planIdentity(plan))|\(kind.rawValue)|\(millis)")
    }

    private func nearMissID(plan: FlightPlan, closest: Date) -> UUID {
        let millis = StableIdentifier.milliseconds(closest)
        return StableIdentifier.uuid(from: "nearmiss|\(planIdentity(plan))|\(millis)")
    }

    /// Enough plan identity to keep event ids distinct across flights. The crossing
    /// time is absolute (it carries the anchor), so two runs of the same flight on
    /// different days already differ; the route and name separate flights that happen
    /// to cross at the same instant.
    private func planIdentity(_ plan: FlightPlan) -> String {
        let departure = plan.departure?.identifier ?? "?"
        let arrival = plan.arrival?.identifier ?? "?"
        return "\(plan.name ?? "")|\(departure)>\(arrival)"
    }

    // MARK: - Numerics

    /// Bisect `g` for its zero in `[low, high]`, where the endpoints bracket a sign
    /// change. Converges to sub-millisecond.
    private func bisectCrossing(_ plan: FlightPlan, _ low: Date, _ high: Date) -> Date {
        var lower = low
        var upper = high
        var gLower = sample(plan, at: lower)?.g ?? 0.0
        for _ in 0..<60 {
            let width = upper.timeIntervalSince(lower)
            if width <= 1e-4 { break }
            let mid = lower.addingTimeInterval(width / 2.0)
            guard let gMid = sample(plan, at: mid)?.g else { break }
            if gMid == 0.0 { return mid }
            if (gLower < 0) != (gMid < 0) {
                upper = mid
            } else {
                lower = mid
                gLower = gMid
            }
        }
        return lower.addingTimeInterval(upper.timeIntervalSince(lower) / 2.0)
    }

    /// `|dh/dt|` at `date` — the numerical, path-inclusive rate of the bisected
    /// function `g`. A 1 s central difference; falls back to the detection-bracket
    /// secant (which is non-zero by construction) if the difference underflows, so
    /// the result is always strictly positive and finite.
    private func crossingRate(_ plan: FlightPlan, at date: Date, fallback: Double) -> Double {
        let delta = 1.0
        if let plus = sample(plan, at: date.addingTimeInterval(delta)),
            let minus = sample(plan, at: date.addingTimeInterval(-delta))
        {
            let rate = abs((plus.g - minus.g) / (2.0 * delta))
            if rate > 1e-12 { return rate }
        }
        let fallbackRate = abs(fallback)
        return fallbackRate > 1e-12 ? fallbackRate : 1e-12
    }

    /// Golden-section minimisation of `|g|` on `[low, high]`, seeded near `guess`.
    private func minimizeAbsG(_ plan: FlightPlan, _ low: Date, _ high: Date, guess: Date) -> Date {
        let inversePhi = 0.6180339887498949
        var a = low.timeIntervalSince(low)  // 0
        var b = high.timeIntervalSince(low)  // width
        func absG(_ offset: Double) -> Double {
            abs(sample(plan, at: low.addingTimeInterval(offset))?.g ?? .greatestFiniteMagnitude)
        }
        var c = b - inversePhi * (b - a)
        var d = a + inversePhi * (b - a)
        var fc = absG(c)
        var fd = absG(d)
        for _ in 0..<50 {
            if b - a <= 1e-3 { break }
            if fc < fd {
                b = d
                d = c
                fd = fc
                c = b - inversePhi * (b - a)
                fc = absG(c)
            } else {
                a = c
                c = d
                fc = fd
                d = a + inversePhi * (b - a)
                fd = absG(d)
            }
        }
        return low.addingTimeInterval((a + b) / 2.0)
    }

    // MARK: - Uncertainty bookkeeping

    /// The induced elevation error, in degrees, from any unresolved gap `state`
    /// falls inside — the gap's worst-case position deviation (nm) as arc degrees.
    private func gapElevationDegrees(plan: FlightPlan, state: FlightState) -> Double {
        guard let gap = plan.unresolvedGap(for: state, using: geodesy) else { return 0.0 }
        return gap.maxDeviationInNauticalMiles / 60.0
    }

    private func dominantSource(depression: Double, floor: Double, gap: Double) -> ElevationSource {
        if gap >= depression && gap >= floor { return .positionGap }
        if depression >= floor { return .depressionModel }
        return .solarFloor
    }

    /// Attribute an unreliable event: if the elevation error alone would still blow
    /// the threshold at a reference mid-latitude rate, the cause is that elevation
    /// term; otherwise the shallow actual rate — grazing geometry.
    private func reliabilityCause(totalElevation: Double, dominant: ElevationSource)
        -> ReliabilityCause
    {
        let elevationDrivenSeconds = totalElevation / Self.referenceMidLatitudeRateDegreesPerSecond
        guard elevationDrivenSeconds > configuration.reliabilityThresholdSeconds else {
            return .grazingGeometry
        }
        switch dominant {
        case .depressionModel: return .depressionModelDisagreement
        case .positionGap: return .unresolvedGap
        case .solarFloor: return .solarPosition
        }
    }
}

extension SolarEventFinder where Calculator == AstronomicalSolarCalculator {
    /// A finder backed by the real astronomy (the compact Meeus/NOAA series).
    public init(
        depressionModels: [any HorizonDepressionModel] = [
            GeometricHorizonDepression(), RefractedHorizonDepression(),
        ],
        configuration: Configuration = .init()
    ) {
        self.init(
            calculator: AstronomicalSolarCalculator(), depressionModels: depressionModels,
            configuration: configuration)
    }
}

/// Wrap an angle in degrees into `0..<360`.
private func normalizedDegrees(_ value: Double) -> Double {
    let remainder = value.truncatingRemainder(dividingBy: 360.0)
    return remainder < 0 ? remainder + 360.0 : remainder
}
