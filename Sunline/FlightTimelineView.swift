import SunlineCore
import SwiftUI

/// The flight timeline: a horizontal band from takeoff to landing, shaded day and
/// night from the sampled solar profile, with each event marked at its position and
/// its uncertainty interval drawn *to scale*.
///
/// The band is the point of the screen — the shape of the flight's daylight should be
/// readable at a glance. Everything is driven by ``SolarEventReport/profile`` and
/// ``SolarEventReport/events``, which come from the same scan, so the shading and the
/// markers cannot disagree.
///
/// The uncertainty interval is deliberately drawn at true scale with no minimum
/// width: at phone width a 7-hour flight is roughly a point per minute, so a reliable
/// event's ±30 s is invisible while a grazing event's several minutes reads clearly.
/// That is the encoding telling the truth about precision for free.
struct FlightTimelineView: View {
    let startTime: Date
    let endTime: Date
    let profile: [SolarProfileSample]
    let events: [SolarEvent]
    let nearMisses: [SolarNearMiss]
    let departureID: String
    let arrivalID: String
    /// The scrubbed instant, shared with the map: dragging the band moves it, and a
    /// cursor marks it. Bound so the map's terminator and aircraft follow in step.
    @Binding var selectedTime: Date

    @ScaledMetric(relativeTo: .body) private var bandHeight: CGFloat = 60
    @ScaledMetric(relativeTo: .body) private var markerSize: CGFloat = 22

    /// A scrub is horizontal by nature, so the drag commits to one of two roles on its
    /// first movement and holds it until the finger lifts: `.scrubbing` moves the
    /// cursor, `.deferred` bows out so a predominantly-vertical drag reaches the
    /// enclosing ScrollView instead. Without this the band's drag gesture swallowed
    /// every vertical drag and the flight page couldn't be scrolled over the timeline.
    private enum ScrubPhase { case idle, scrubbing, deferred }
    @State private var scrubPhase: ScrubPhase = .idle

    private var totalSeconds: TimeInterval { max(1, endTime.timeIntervalSince(startTime)) }

    /// Markers ride the upper part of the band; the to-scale uncertainty bar rides the
    /// lower part, so a wide interval is never hidden behind its own glyph.
    private var markerCenterY: CGFloat { bandHeight * 0.36 }
    private var uncertaintyCenterY: CGFloat { bandHeight * 0.78 }

    /// Fraction `0...1` of the flight window at `date`.
    private func fraction(of date: Date) -> Double {
        min(1, max(0, date.timeIntervalSince(startTime) / totalSeconds))
    }

    var body: some View {
        VStack(spacing: 6) {
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .topLeading) {
                    Canvas { context, size in
                        drawDayNight(&context, size)
                        drawGaps(&context, size)
                        drawUncertainty(&context, size)
                        drawCrossingTicks(&context, size)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                    ForEach(nearMisses) { nearMiss in
                        marker(
                            systemName: "sun.horizon.fill", x: fraction(of: nearMiss.time) * width,
                            size: markerSize * 0.72, style: AnyShapeStyle(.secondary))
                    }
                    ForEach(Array(events.enumerated()), id: \.element.id) { index, event in
                        marker(
                            systemName: event.kind == .sunrise ? "sunrise.fill" : "sunset.fill",
                            x: markerX(for: event, at: index, width: width),
                            size: markerSize, style: AnyShapeStyle(.tint))
                    }
                    scrubCursor(x: fraction(of: selectedTime) * width)
                }
                .contentShape(Rectangle())
                .gesture(
                    // A small minimumDistance lets the enclosing ScrollView win a
                    // vertical drag; the direction check then keeps only the horizontal
                    // ones. Once committed to scrubbing we snap the cursor to the finger
                    // straight away, so it still feels immediate despite the tiny
                    // initial threshold.
                    DragGesture(minimumDistance: 6)
                        .onChanged { value in
                            switch scrubPhase {
                            case .deferred:
                                return
                            case .idle:
                                guard
                                    abs(value.translation.width)
                                        >= abs(value.translation.height)
                                else {
                                    scrubPhase = .deferred
                                    return
                                }
                                scrubPhase = .scrubbing
                                fallthrough
                            case .scrubbing:
                                let fraction = min(1, max(0, value.location.x / max(1, width)))
                                selectedTime = startTime.addingTimeInterval(
                                    totalSeconds * fraction)
                            }
                        }
                        .onEnded { _ in scrubPhase = .idle }
                )
            }
            .frame(height: bandHeight)
            .accessibilityElement()
            .accessibilityLabel("Flight timeline from \(departureID) to \(arrivalID)")

            endpoints
        }
    }

    /// A thin vertical cursor at the scrubbed instant, drawn over the shading so the
    /// current time is always locatable while dragging. One affordance, not two: the line
    /// alone marks the position, so there is no separate handle dot to place.
    private func scrubCursor(x: CGFloat) -> some View {
        Capsule()
            .fill(.primary)
            .frame(width: 2, height: bandHeight)
            .position(x: x, y: bandHeight / 2)
            .allowsHitTesting(false)
    }

    // MARK: - Endpoints

    private var endpoints: some View {
        HStack(alignment: .firstTextBaseline) {
            endpoint(id: departureID, time: startTime, alignment: .leading)
            Spacer(minLength: 8)
            endpoint(id: arrivalID, time: endTime, alignment: .trailing)
        }
        .font(.caption)
    }

    private func endpoint(id: String, time: Date, alignment: HorizontalAlignment) -> some View {
        VStack(alignment: alignment, spacing: 1) {
            Text(id).fontWeight(.semibold).foregroundStyle(.primary)
            Text(TimelineFormat.zuluShort(time)).foregroundStyle(.secondary).monospacedDigit()
        }
    }

    // MARK: - Markers

    /// Where an event sits on the band. A determined event uses its own time; an
    /// indeterminable one has no time, so it is placed on the profile's zero-crossing
    /// for its bracket — which is exactly where the day/night boundary already is.
    private func markerX(for event: SolarEvent, at index: Int, width: CGFloat) -> CGFloat {
        if let time = event.time { return fraction(of: time) * width }
        let crossings = crossingFractions
        if index < crossings.count { return crossings[index] * width }
        return width / 2
    }

    private func marker(systemName: String, x: CGFloat, size: CGFloat, style: AnyShapeStyle)
        -> some View
    {
        Image(systemName: systemName)
            .font(.system(size: size))
            .symbolRenderingMode(.monochrome)
            .foregroundStyle(style)
            .padding(3)
            .background(.background, in: Circle())
            .position(x: x, y: markerCenterY)
            .allowsHitTesting(false)
    }

    // MARK: - Canvas drawing

    /// Day (positive `elevation − threshold`) and night (negative) filled segment by
    /// segment, splitting a straddling pair exactly at the interpolated crossing so
    /// the boundary lands under the marker.
    private func drawDayNight(_ context: inout GraphicsContext, _ size: CGSize) {
        guard profile.count >= 2 else { return }
        // Night is the neutral base; day is the warm accent laid over it.
        context.fill(Path(CGRect(origin: .zero, size: size)), with: .style(.quaternary))

        for index in 0..<(profile.count - 1) {
            let a = profile[index].elevationMinusThresholdDegrees
            let b = profile[index + 1].elevationMinusThresholdDegrees
            let xa = fraction(of: profile[index].time) * size.width
            let xb = fraction(of: profile[index + 1].time) * size.width

            if a * b < 0 {
                let crossFraction = a / (a - b)  // 0…1 within the pair
                let xc = xa + (xb - xa) * crossFraction
                if a > 0 { fillDay(&context, from: xa, to: xc, size) }
                if b > 0 { fillDay(&context, from: xc, to: xb, size) }
            } else if a + b >= 0 {
                fillDay(&context, from: xa, to: xb, size)
            }
        }
    }

    private func fillDay(
        _ context: inout GraphicsContext, from x0: CGFloat, to x1: CGFloat, _ size: CGSize
    ) {
        guard x1 > x0 else { return }
        context.fill(
            Path(CGRect(x: x0, y: 0, width: x1 - x0, height: size.height)),
            with: .style(.tint.opacity(0.85)))
    }

    /// Mark the stretches interpolated across an unresolved gap with a thin dashed
    /// line hugging the bottom edge — enough to say "the track here is guessed"
    /// without competing with the day/night shading, which is the primary signal.
    /// The dashes match the route's gap styling on the map. Kept deliberately light:
    /// dead reckoning will resolve most of these gaps and erase the marks.
    private func drawGaps(_ context: inout GraphicsContext, _ size: CGSize) {
        let y = size.height - 2.5
        for run in gapRuns {
            let x0 = fraction(of: run.start) * size.width
            let x1 = fraction(of: run.end) * size.width
            guard x1 > x0 else { continue }
            var line = Path()
            line.move(to: CGPoint(x: x0, y: y))
            line.addLine(to: CGPoint(x: x1, y: y))
            context.stroke(
                line, with: .style(.secondary),
                style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 3]))
        }
    }

    /// Each determined event's ± interval as a bar in the lower band, at true scale
    /// with no minimum width: a reliable ±30 s collapses below a pixel (invisible),
    /// while a grazing ±6 min reads clearly. The bar is drawn in the primary colour so
    /// it contrasts over both the day and night shading it straddles.
    private func drawUncertainty(_ context: inout GraphicsContext, _ size: CGSize) {
        let barHeight = max(3, size.height * 0.08)
        let y = uncertaintyCenterY - barHeight / 2
        for event in events {
            guard let time = event.time, let worst = event.worstCaseSeconds else { continue }
            let center = fraction(of: time) * size.width
            let half = CGFloat(worst / totalSeconds) * size.width
            let rect = CGRect(x: center - half, y: y, width: half * 2, height: barHeight)
            let radius = min(barHeight / 2, half)
            context.fill(
                Path(roundedRect: rect, cornerRadius: radius), with: .style(.primary.opacity(0.55)))
        }
    }

    /// A thin tick at each crossing, tying the marker to the shading boundary.
    private func drawCrossingTicks(_ context: inout GraphicsContext, _ size: CGSize) {
        for fraction in crossingFractions {
            let x = fraction * size.width
            var tick = Path()
            tick.move(to: CGPoint(x: x, y: 0))
            tick.addLine(to: CGPoint(x: x, y: size.height))
            context.stroke(tick, with: .style(.primary.opacity(0.35)), lineWidth: 1)
        }
    }

    // MARK: - Derived geometry

    /// The interpolated fractions of every strict sign change in the profile — the
    /// same zeros the finder reports as events, in the same order.
    private var crossingFractions: [Double] {
        guard profile.count >= 2 else { return [] }
        var result: [Double] = []
        for index in 0..<(profile.count - 1) {
            let a = profile[index].elevationMinusThresholdDegrees
            let b = profile[index + 1].elevationMinusThresholdDegrees
            guard a * b < 0 else { continue }
            let fa = fraction(of: profile[index].time)
            let fb = fraction(of: profile[index + 1].time)
            result.append(fa + (fb - fa) * (a / (a - b)))
        }
        return result
    }

    /// Contiguous runs of samples that share one unresolved-gap id, as time spans.
    private var gapRuns: [(start: Date, end: Date)] {
        var runs: [(start: Date, end: Date)] = []
        var current: (id: UnresolvedGap.ID, start: Date, end: Date)?
        for sample in profile {
            if let id = sample.unresolvedGapID {
                if var open = current, open.id == id {
                    open.end = sample.time
                    current = open
                } else {
                    if let open = current { runs.append((open.start, open.end)) }
                    current = (id, sample.time, sample.time)
                }
            } else if let open = current {
                runs.append((open.start, open.end))
                current = nil
            }
        }
        if let open = current { runs.append((open.start, open.end)) }
        return runs
    }
}
