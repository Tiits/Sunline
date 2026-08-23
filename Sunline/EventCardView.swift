import SunlineCore
import SwiftUI

/// One card per solar event: readable rather than diagnostic. The UTC time leads;
/// everything else — elapsed since takeoff, the Sun's side relative to the track,
/// position and level, the timing interval — supports it. Caveats appear only when
/// they are actionable.
struct EventCardView: View {
    let event: SolarEvent
    /// Takeoff (the flight-window start), for the elapsed-since-takeoff line.
    let startTime: Date
    /// The crew observation recorded against this event, if any.
    var observation: FlightObservation? = nil
    /// Whether that observation was rebound to this event after a takeoff change (its
    /// recorded event id no longer matched, so it was matched by kind instead).
    var observationRebound: Bool = false
    /// Opens observation entry for this event. `nil` when the affordance is unavailable
    /// (the sample, or a not-yet-saved import) — then no "I saw this" control appears.
    var onRecord: (() -> Void)? = nil

    private var side: RelativeSide { RelativeSide(relativeBearing: event.relativeBearing) }

    /// The precision this event's ± bound earns, applied to every time it shows so the
    /// displayed resolution never outruns the uncertainty.
    private var precision: DisplayPrecision {
        DisplayPrecision(worstCaseSeconds: event.worstCaseSeconds)
    }

    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 14) {
                timeBlock
                Divider()
                HStack(alignment: .center, spacing: 16) {
                    RelativeSunDial(relativeBearing: event.relativeBearing)
                    details
                }
                if !warnings.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(warnings, id: \.self) { warning in
                            Label(warning, systemImage: "exclamationmark.triangle")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                if onRecord != nil {
                    Divider()
                    observationSection
                }
            }
        } label: {
            Label(
                event.kind == .sunrise ? "Sunrise" : "Sunset",
                systemImage: event.kind == .sunrise ? "sunrise.fill" : "sunset.fill"
            )
            .font(.headline)
            .foregroundStyle(.tint)
        }
    }

    // MARK: - Observation ("I saw this")

    @ViewBuilder private var observationSection: some View {
        if let observation {
            Button {
                onRecord?()
            } label: {
                observedRow(observation)
            }
            .buttonStyle(.plain)
            .accessibilityHint("Edit this observation")
        } else {
            Button {
                onRecord?()
            } label: {
                Label("I saw this", systemImage: "eye.fill")
                    .font(.headline)
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(.bordered)
            .accessibilityHint(
                "Record the time you observed this \(event.kind == .sunrise ? "sunrise" : "sunset")"
            )
        }
    }

    /// The recorded observation, with the observed − computed delta given top billing —
    /// that number is what the calibration is for.
    private func observedRow(_ observation: FlightObservation) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "eye.fill")
                .foregroundStyle(.tint)
                .font(.subheadline)
                .padding(.top, 2)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 8) {
                    Text("Observed \(TimelineFormat.zulu(observation.observedTime))")
                        .font(.subheadline.weight(.medium))
                        .monospacedDigit()
                    if let delta {
                        Text(TimelineFormat.signedDelta(delta))
                            .font(.subheadline.weight(.bold))
                            .monospacedDigit()
                            .foregroundStyle(.tint)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 1)
                            .background(.tint.opacity(0.15), in: Capsule())
                    }
                }
                Text(delta != nil ? "vs computed" : "no computed time to compare")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let suspect = suspectAnchorLabel(observation) {
                    Label(suspect, systemImage: "exclamationmark.triangle")
                        .font(.caption2)
                        .foregroundStyle(.orange)
                }
                if observationRebound {
                    Label(
                        "Re-bound after takeoff change", systemImage: "arrow.triangle.2.circlepath"
                    )
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                }
                if let note = observation.note, !note.isEmpty {
                    Text(note)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "square.and.pencil")
                .foregroundStyle(.secondary)
                .font(.footnote)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Observed − computed for the recorded observation, when both exist.
    private var delta: TimeInterval? {
        guard let observation, let computed = event.time else { return nil }
        return observation.observedTime.timeIntervalSince(computed)
    }

    /// A flag when the observation was taken against a placeholder anchor rather than the
    /// actual takeoff — the datum measures the delay, not the depression residual, so it
    /// should read as suspect. `nil` for a trustworthy (`.manual`) or unknown anchor.
    private func suspectAnchorLabel(_ observation: FlightObservation) -> String? {
        guard let source = observation.anchorSource, source != .manual else { return nil }
        return "Anchored to \(FlightSummary.takeoffSourceName(source)) takeoff"
    }

    // MARK: - Time

    @ViewBuilder private var timeBlock: some View {
        switch event.timing {
        case .determined(let time, _):
            VStack(alignment: .leading, spacing: 2) {
                Text(TimelineFormat.zulu(time, precision: precision))
                    .font(.system(.largeTitle, design: .rounded).weight(.semibold))
                    .monospacedDigit()
                Text(
                    "\(TimelineFormat.elapsed(time.timeIntervalSince(startTime), precision: precision)) since takeoff"
                )
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            }
        case .indeterminable:
            VStack(alignment: .leading, spacing: 2) {
                Text("Time indeterminable")
                    .font(.system(.title2, design: .rounded).weight(.semibold))
                Text("disc lingers on the horizon")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
    }

    // MARK: - Details

    private var details: some View {
        VStack(alignment: .leading, spacing: 6) {
            detail(icon: "location.north.line", "Sun \(side.label)")
            detail(icon: "mappin.and.ellipse", TimelineFormat.coordinate(event.coordinate))
            detail(
                icon: "airplane",
                TimelineFormat.flightLevel(altitudeInMeters: event.altitudeInMeters))
            if let earliest = event.earliest, let latest = event.latest {
                detail(
                    icon: "clock",
                    "\(TimelineFormat.zulu(earliest, precision: precision)) – \(TimelineFormat.zulu(latest, precision: precision))"
                )
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func detail(icon: String, _ text: String) -> some View {
        Label {
            Text(text).foregroundStyle(.primary)
        } icon: {
            Image(systemName: icon).foregroundStyle(.secondary)
        }
        .font(.subheadline)
    }

    // MARK: - Warnings (only when actionable)

    private var warnings: [String] {
        var result: [String] = []
        switch event.timing {
        case .indeterminable:
            result.append(
                "The Sun lingers on the horizon for over an hour here — no single time describes it."
            )
        case .determined where !event.isReliable:
            result.append(Self.reliabilityMessage(event.reliabilityCause))
        case .determined:
            break
        }
        // Magnitude-gated, not presence-gated: only warn when the gap is the dominant
        // uncertainty (see `SolarEvent.positionGapIsMaterial`). A tiny residual gap
        // left after dead reckoning contributes a couple of seconds and must not fire
        // this — a false alarm trains the crew to ignore the warning that matters.
        if event.positionGapIsMaterial, event.reliabilityCause != .unresolvedGap {
            result.append(
                "Position uncertain on this leg — the route is interpolated across waypoints without coordinates."
            )
        }
        return result
    }

    private static func reliabilityMessage(_ cause: ReliabilityCause?) -> String {
        switch cause {
        case .grazingGeometry:
            return "Grazing crossing — the Sun skims the horizon, so this time is imprecise."
        case .unresolvedGap:
            return "Interpolated across an unresolved gap, so this time is uncertain."
        case .depressionModelDisagreement:
            return "Horizon-refraction uncertainty makes this time imprecise."
        case .solarPosition:
            return "Solar-position uncertainty makes this time imprecise."
        case nil:
            return "This time is imprecise."
        }
    }
}

/// A small dial that reads faster than the number: an aircraft pointing up with the
/// Sun placed at its relative bearing. Kept simple — SF Symbols in a ZStack with one
/// rotation, exactly as the brief asks.
struct RelativeSunDial: View {
    let relativeBearing: Double

    @ScaledMetric(relativeTo: .body) private var diameter: CGFloat = 64

    private var radius: CGFloat { diameter / 2 - 9 }

    var body: some View {
        ZStack {
            Circle()
                .stroke(.quaternary, lineWidth: 1)
            Image(systemName: "airplane")
                .font(.system(size: diameter * 0.28))
                .foregroundStyle(.secondary)
                .rotationEffect(.degrees(-90))  // the glyph points east; aim the nose up
            Image(systemName: "sun.max.fill")
                .font(.system(size: diameter * 0.22))
                .foregroundStyle(.tint)
                .offset(
                    x: radius * sin(relativeBearing * .pi / 180),
                    y: -radius * cos(relativeBearing * .pi / 180))
        }
        .frame(width: diameter, height: diameter)
        .accessibilityHidden(true)
    }
}

/// A crew observation the current report can no longer place — kept and shown rather
/// than dropped, with the observed time (the fact) still legible.
struct UnmatchedObservationRow: View {
    let observation: FlightObservation

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: observation.kind == .sunrise ? "sunrise" : "sunset")
                .foregroundStyle(.secondary)
                .font(.subheadline)
            VStack(alignment: .leading, spacing: 2) {
                Text(
                    "\(observation.kind == .sunrise ? "Sunrise" : "Sunset") observed \(TimelineFormat.zulu(observation.observedTime))"
                )
                .font(.subheadline.weight(.medium))
                .monospacedDigit()
                Text("No matching event on this route")
                    .font(.caption)
                if let source = observation.anchorSource, source != .manual {
                    Label(
                        "Anchored to \(FlightSummary.takeoffSourceName(source)) takeoff",
                        systemImage: "exclamationmark.triangle"
                    )
                    .font(.caption2)
                    .foregroundStyle(.orange)
                }
                if let note = observation.note, !note.isEmpty {
                    Text(note).font(.footnote)
                }
            }
            Spacer(minLength: 0)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// A grazing approach that did not cross — shown, but subordinate to real events.
struct NearMissRow: View {
    let nearMiss: SolarNearMiss

    private var side: RelativeSide { RelativeSide(relativeBearing: nearMiss.relativeBearing) }

    /// "stayed 0.03° above the horizon" (positive: remained day) / "below" (night).
    private var approachText: String {
        let magnitude = String(format: "%.2f", abs(nearMiss.closestApproachDegrees))
        let sideWord = nearMiss.closestApproachDegrees >= 0 ? "above" : "below"
        return "stayed \(magnitude)° \(sideWord) the horizon"
    }

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "sun.horizon.fill")
                .foregroundStyle(.secondary)
                .font(.subheadline)
            VStack(alignment: .leading, spacing: 2) {
                Text("Near-miss · \(TimelineFormat.zulu(nearMiss.time))")
                    .font(.subheadline.weight(.medium))
                    .monospacedDigit()
                Text("\(approachText) · Sun \(side.label)")
                Text(
                    "\(TimelineFormat.coordinate(nearMiss.coordinate)) · \(TimelineFormat.flightLevel(altitudeInMeters: nearMiss.altitudeInMeters))"
                )
            }
            .font(.footnote)
        }
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
