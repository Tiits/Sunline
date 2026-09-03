import SunlineCore
import SwiftUI

/// A left-to-right day/night gradient for a library row, derived from a flight's own solar
/// profile. Leading is takeoff, trailing is landing — the timeline's orientation — fading
/// from a deep night blue to a warm sunrise gold. So the row becomes a miniature of the
/// flight: deep blue for a night crossing that never sees a sunrise, a blue-into-gold fade
/// where the sun rises, gold-into-blue where it sets, and flat where nothing happens.
///
/// It reads the finished ``SolarEventReport`` that is already on the record — no
/// recomputation. The colour stops are placed at the crossing fractions (two or three per
/// crossing), not one per profile sample, so the gradient is exact and cheap; each crossing
/// is a soft band centred on the crossing so a dawn reads as a dawn, not a hard line.
///
/// ## One palette, two strengths
///
/// The same deep hues in both schemes — a deep amber day and a deep navy night — so the
/// look is consistent and sober rather than candy-bright. Dark mode paints them opaque, a
/// low-luminance surface that keeps white text legible on black. Light mode paints the same
/// hues translucent, so they read as a soft, elegant wash over the near-white list rather
/// than a saturated block. The row text colours are pinned (see ``LibraryView``), so the
/// gradient never has to survive a selection highlight recolouring the labels on top of it.
enum FlightProfileGradient {

    /// The day and night endpoints. One base hue each; the alpha does the per-scheme work.
    /// These are the knobs: push the alphas up for more punch, down if the text gets muddy.
    private struct Palette {
        let day: Color
        let night: Color
    }

    private static func palette(_ scheme: ColorScheme) -> Palette {
        // Same blue/gold family in both schemes, but tuned to the ground it sits on. Dark
        // mode uses deep, low-luminance surfaces, near-opaque on black. Light mode uses
        // brighter, more saturated hues at moderate alpha: high-luminance enough that the
        // pinned black text stays legible, yet still a translucent wash rather than a slab.
        switch scheme {
        case .dark:
            return Palette(
                day: Color(red: 0.50, green: 0.37, blue: 0.13).opacity(0.85),  // deep amber
                night: Color(red: 0.16, green: 0.25, blue: 0.47).opacity(0.85))  // deep navy
        default:
            return Palette(
                day: Color(red: 0.80, green: 0.59, blue: 0.18).opacity(0.54),  // amber-gold
                night: Color(red: 0.24, green: 0.43, blue: 0.76).opacity(0.46))  // deep azure
        }
    }

    /// Half-width of a crossing's fade, as a fraction of the row. A crossing near a
    /// neighbour (or an endpoint) shrinks its band to stay clear of it, so bands never
    /// overlap and the stop locations stay monotonic.
    private static let maxBandHalf = 0.13

    /// The row's background gradient for the flight window `[startTime, endTime]`.
    static func gradient(
        startTime: Date, endTime: Date, report: SolarEventReport, colorScheme: ColorScheme
    ) -> LinearGradient {
        LinearGradient(
            stops: stops(
                startTime: startTime, endTime: endTime, report: report,
                colorScheme: colorScheme),
            startPoint: .leading,
            endPoint: .trailing)
    }

    /// Flat single colour with no crossing; a soft band at each crossing otherwise.
    static func stops(
        startTime: Date, endTime: Date, report: SolarEventReport, colorScheme: ColorScheme
    ) -> [Gradient.Stop] {
        let palette = palette(colorScheme)
        let crossings = crossingFractions(startTime: startTime, endTime: endTime, report: report)
        let startsDay = startsInDay(report)

        // Segment 0 is before the first crossing; each crossing flips day/night.
        func color(segment: Int) -> Color {
            let isDay = segment.isMultiple(of: 2) ? startsDay : !startsDay
            return isDay ? palette.day : palette.night
        }

        guard !crossings.isEmpty else {
            // No events: a flat, single-colour row — correct and informative.
            let color = color(segment: 0)
            return [.init(color: color, location: 0), .init(color: color, location: 1)]
        }

        // Bounds bracket each crossing with its neighbours (or the row ends) so a band can
        // be sized to never reach the adjacent crossing.
        let bounds = [0.0] + crossings + [1.0]
        var stops: [Gradient.Stop] = [.init(color: color(segment: 0), location: 0)]
        for (index, fraction) in crossings.enumerated() {
            let left = bounds[index]
            let right = bounds[index + 2]
            // 0.5 of the gap on either side, so two adjacent bands meet at most at their
            // shared midpoint — the locations stay non-decreasing.
            let band = min(maxBandHalf, (fraction - left) * 0.5, (right - fraction) * 0.5)
            stops.append(.init(color: color(segment: index), location: max(0, fraction - band)))
            stops.append(
                .init(color: color(segment: index + 1), location: min(1, fraction + band)))
        }
        stops.append(.init(color: color(segment: crossings.count), location: 1))
        return stops
    }

    /// Whether the flight is in daylight at takeoff — the colour of the leftmost segment.
    /// The profile's first sample is the ground truth; its sign is day (`≥ 0`) or night.
    /// With no profile, the first event's kind implies the state before it (a sunset means
    /// it began in day); with neither, night.
    private static func startsInDay(_ report: SolarEventReport) -> Bool {
        if let first = report.profile.first {
            return first.elevationMinusThresholdDegrees >= 0
        }
        if let first = report.events.first {
            return first.kind == .sunset
        }
        return false
    }

    /// The crossing fractions `0...1` of the flight window, in ascending order.
    ///
    /// Taken from the profile's sign changes — the same zeros the finder reports as events,
    /// in the same order and at the same places the timeline draws them, so the row and the
    /// timeline cannot disagree, and an event whose *time* is indeterminable still lands a
    /// boundary. This is a single pass that yields only the two or three crossings, not a
    /// stop per sample. Falls back to determined event times when the window was too short
    /// to have sampled a profile.
    private static func crossingFractions(
        startTime: Date, endTime: Date, report: SolarEventReport
    ) -> [Double] {
        let total = max(1, endTime.timeIntervalSince(startTime))
        func fraction(of date: Date) -> Double {
            min(1, max(0, date.timeIntervalSince(startTime) / total))
        }

        let profile = report.profile
        if profile.count >= 2 {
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

        return report.events.compactMap { $0.time.map(fraction) }.sorted()
    }
}
