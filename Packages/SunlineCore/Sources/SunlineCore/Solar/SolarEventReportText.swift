import Foundation

/// A single, shared plain-text rendering of a solar-event report.
///
/// This is the one place a ``SolarEventReport`` (and its events and near-misses)
/// is turned into human-readable text. The app renders exactly this string on
/// screen and the `SolarEventFinder` tests assert against exactly this string, so
/// the two cannot drift: the walking-skeleton acceptance check ("the app shows the
/// same block the LX19 test prints") is true *by construction*, not by two copies
/// of a format string happening to agree.
///
/// The format is deliberately terse — one line per event — and every number is
/// printed in a fixed, locale-independent form via `String(format:)`. Times are
/// UTC (`HH:MM:SSZ`). No value is rounded away silently: the uncertainty terms
/// (`depression`/`floor`/`gap`/`total`), the crossing rate, and the disc-crossing
/// duration are all shown, matching the honesty the finder computes.

extension SolarEventReport {
    /// The whole report as text: one line per event, then one per near-miss, both in
    /// route (time) order, joined by newlines. Empty string when nothing was found.
    public var formattedText: String {
        var lines: [String] = []
        lines.append(contentsOf: events.map(\.formattedLine))
        lines.append(contentsOf: nearMisses.map(\.formattedLine))
        return lines.joined(separator: "\n")
    }
}

extension SolarEvent {
    /// One line summarising this event: kind, timing (or `INDETERMINABLE`), position,
    /// flight level, Sun/track geometry, crossing rate, disc-crossing duration, and
    /// the full elevation-uncertainty budget.
    public var formattedLine: String {
        let timingText: String
        switch timing {
        case .determined(let time, let seconds):
            timingText = "\(SolarReportFormat.time(time)) ±\(SolarReportFormat.f0(seconds)) s"
        case .indeterminable:
            timingText = "INDETERMINABLE (disc lingers)"
        }
        let fields = [
            "\(kind.rawValue.uppercased()) \(timingText)",
            SolarReportFormat.coordinate(coordinate),
            "FL\(SolarReportFormat.f0(altitudeInMeters / VerticalState.metersPerFoot / 100))",
            "sun az \(SolarReportFormat.f1(solarAzimuth))",
            "track \(SolarReportFormat.f1(trackDegrees))",
            "relative \(SolarReportFormat.f1(relativeBearing))",
            "dh/dt \(SolarReportFormat.e2(uncertainty.crossingRateDegreesPerSecond)) deg/s",
            "disc-crossing \(SolarReportFormat.f0(discCrossingSeconds)) s",
            "depression ±\(SolarReportFormat.f4(uncertainty.depressionModelHalfWidthDegrees))",
            "floor \(SolarReportFormat.f4(uncertainty.solarFloorDegrees))",
            "gap \(SolarReportFormat.f4(uncertainty.positionGapDegrees))",
            "total \(SolarReportFormat.f4(uncertainty.totalElevationDegrees))",
        ]
        return fields.joined(separator: ", ")
    }
}

extension SolarNearMiss {
    /// One line summarising a grazing approach that did not cross: time, position,
    /// flight level, geometry, and the signed closest approach against its budget.
    public var formattedLine: String {
        let fields = [
            "NEAR-MISS \(SolarReportFormat.time(time))",
            SolarReportFormat.coordinate(coordinate),
            "FL\(SolarReportFormat.f0(altitudeInMeters / VerticalState.metersPerFoot / 100))",
            "sun az \(SolarReportFormat.f1(solarAzimuth))",
            "track \(SolarReportFormat.f1(trackDegrees))",
            "relative \(SolarReportFormat.f1(relativeBearing))",
            "closest \(SolarReportFormat.signed4(closestApproachDegrees))",
            "within \(SolarReportFormat.f4(elevationUncertaintyDegrees))",
        ]
        return fields.joined(separator: ", ")
    }
}

/// Fixed, locale-independent formatting primitives shared by the report lines.
enum SolarReportFormat {
    /// A UTC calendar for `HH:MM:SSZ` timestamps, built once.
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    /// `HH:MM:SSZ` in UTC.
    static func time(_ date: Date) -> String {
        let c = utc.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02dZ", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    /// `51.84N 25.19W` — two decimals, hemisphere suffix, no degree sign.
    static func coordinate(_ c: Coordinate) -> String {
        String(
            format: "%.2f%@ %.2f%@",
            abs(c.latitude), c.latitude >= 0 ? "N" : "S",
            abs(c.longitude), c.longitude >= 0 ? "E" : "W")
    }

    static func f0(_ value: Double) -> String { String(format: "%.0f", value) }
    static func f1(_ value: Double) -> String { String(format: "%.1f", value) }
    static func f4(_ value: Double) -> String { String(format: "%.4f", value) }
    static func e2(_ value: Double) -> String { String(format: "%.2e", value) }
    static func signed4(_ value: Double) -> String { String(format: "%+.4f", value) }
}
