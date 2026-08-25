import Foundation
import SunlineCore

/// Pure presentation helpers for the timeline and event cards.
///
/// These are display formatting only — turning the core's value types into the
/// strings and derived numbers the UI shows. No astronomy or geodesy lives here (the
/// boundary rule); a flight-level or a left/right side is arithmetic on values the
/// core already computed.
enum TimelineFormat {

    /// A UTC calendar for `HH:MM:SSZ` timestamps, built once.
    private static let utc: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }()

    /// `HH:MM:SSZ` in UTC — the primary, unambiguous time the crew reads.
    static func zulu(_ date: Date) -> String {
        let c = utc.dateComponents([.hour, .minute, .second], from: date)
        return String(format: "%02d:%02d:%02dZ", c.hour ?? 0, c.minute ?? 0, c.second ?? 0)
    }

    /// `HH:MMZ` in UTC — the shorter form for endpoint labels.
    static func zuluShort(_ date: Date) -> String {
        let c = utc.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02dZ", c.hour ?? 0, c.minute ?? 0)
    }

    /// Elapsed since takeoff as `+H:MM:SS` — the number that maps onto the OFP's TTM
    /// column the crew has in front of them. Negative intervals are clamped to zero.
    static func elapsed(_ interval: TimeInterval) -> String {
        let total = Int(max(0, interval).rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        return String(format: "+%d:%02d:%02d", hours, minutes, seconds)
    }

    /// A UTC timestamp at the precision the event's uncertainty earns: `HH:MM:SSZ`
    /// when `precision` is `.seconds`, `HH:MMZ` rounded to the nearest minute when
    /// `.minutes`. Never shows a seconds field the ± bound can't support.
    static func zulu(_ date: Date, precision: DisplayPrecision) -> String {
        switch precision {
        case .seconds:
            return zulu(date)
        case .minutes:
            let c = utc.dateComponents([.hour, .minute], from: roundedToMinute(date))
            return String(format: "%02d:%02dZ", c.hour ?? 0, c.minute ?? 0)
        }
    }

    /// Elapsed since takeoff at the precision the event's uncertainty earns: `+H:MM:SS`
    /// when `.seconds`, `+H:MM` rounded to the nearest minute when `.minutes`. Negative
    /// intervals are clamped to zero.
    static func elapsed(_ interval: TimeInterval, precision: DisplayPrecision) -> String {
        let clamped = max(0, interval)
        switch precision {
        case .seconds:
            return elapsed(clamped)
        case .minutes:
            let totalMinutes = Int((clamped / 60).rounded())
            return String(format: "+%d:%02d", totalMinutes / 60, totalMinutes % 60)
        }
    }

    /// A signed observed-minus-computed delta, `+M:SS` / `−M:SS` (or `±H:MM:SS` past an
    /// hour) — the number the whole observation exercise exists to produce. Positive
    /// means the crew saw the event *later* than computed. Uses a true minus sign so it
    /// reads cleanly and VoiceOver speaks "minus".
    static func signedDelta(_ interval: TimeInterval) -> String {
        let sign = interval < 0 ? "\u{2212}" : "+"
        let total = Int(abs(interval).rounded())
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%@%d:%02d:%02d", sign, hours, minutes, seconds)
        }
        return String(format: "%@%d:%02d", sign, minutes, seconds)
    }

    /// `date` rounded to the nearest whole minute.
    private static func roundedToMinute(_ date: Date) -> Date {
        let t = date.timeIntervalSinceReferenceDate
        return Date(timeIntervalSinceReferenceDate: (t / 60).rounded() * 60)
    }

    /// A flight level string from a pressure altitude in metres, e.g. `FL270`.
    static func flightLevel(altitudeInMeters: Double) -> String {
        let level =
            altitudeInMeters / VerticalState.metersPerFoot / VerticalState.feetPerFlightLevel
        return "FL\(Int(level.rounded()))"
    }

    /// The waypoint's vertical state as the OFP prints it: `FL390`, `GND`, `CLB`, `DSC`.
    static func verticalLabel(_ vertical: VerticalState) -> String {
        switch vertical {
        case .ground: return "GND"
        case .level(let flightLevel): return "FL\(flightLevel)"
        case .climbing: return "CLB"
        case .descending: return "DSC"
        }
    }

    /// `51.84°N 25.19°W` — two decimals with hemisphere suffixes.
    static func coordinate(_ c: Coordinate) -> String {
        String(
            format: "%.2f°%@ %.2f°%@",
            abs(c.latitude), c.latitude >= 0 ? "N" : "S",
            abs(c.longitude), c.longitude >= 0 ? "E" : "W")
    }
}

/// How precisely a time may honestly be shown for an event, given its ± bound.
///
/// Showing "19:46:22Z" for an event uncertain by six minutes is false precision, so
/// the displayed resolution is capped at the uncertainty: seconds only when the bound
/// is under a minute, whole minutes otherwise. The uncertainty already lives on the
/// event — this just makes the display respect it.
enum DisplayPrecision {
    case seconds
    case minutes

    /// The precision an event's `worstCaseSeconds` earns — `.minutes` when the bound
    /// is a minute or more, or absent (an indeterminable time has none to show).
    init(worstCaseSeconds: Double?) {
        self = (worstCaseSeconds ?? .infinity) < 60 ? .seconds : .minutes
    }
}

/// The Sun's bearing relative to the aircraft track, expressed the way a crew reads
/// it: near the nose or tail simply "ahead" or "behind", and a signed left/right
/// magnitude only through the beam where that framing is actually useful.
///
/// Relative bearing is measured clockwise from the nose (0 = dead ahead, 90 = right
/// wing, 180 = astern, 270 = left wing). "176° left" is arithmetically right but
/// communicatively wrong — at 176° the Sun is behind you, not off your left shoulder.
/// So within 15° of the nose it reads "ahead", within 15° of the tail "behind", and
/// only in between does the side framing apply: 217.8° becomes "142° left".
struct RelativeSide {
    enum Side { case ahead, behind, left, right }
    let side: Side
    /// Degrees off the nose toward `side`, `0...180`. Not shown for ahead/behind.
    let magnitude: Int
    /// The raw relative bearing, `0..<360`, for the dial.
    let bearingDegrees: Double

    /// Within this many degrees of the nose (0°) or tail (180°) the left/right framing
    /// stops describing anything a crew would say, so the label collapses to a word.
    private static let noseTailConeDegrees = 15.0

    init(relativeBearing: Double) {
        let r = relativeBearing.truncatingRemainder(dividingBy: 360)
        let normalized = r < 0 ? r + 360 : r
        self.bearingDegrees = normalized

        if abs(normalized - 180) <= Self.noseTailConeDegrees {
            side = .behind
            magnitude = 180
        } else if normalized <= Self.noseTailConeDegrees
            || normalized >= 360 - Self.noseTailConeDegrees
        {
            side = .ahead
            magnitude = 0
        } else if normalized < 180 {
            side = .right
            magnitude = Int(normalized.rounded())
        } else {
            side = .left
            magnitude = Int((360 - normalized).rounded())
        }
    }

    /// "142° left", "13° right", "ahead", "behind".
    var label: String {
        switch side {
        case .ahead: return "ahead"
        case .behind: return "behind"
        case .left: return "\(magnitude)° left"
        case .right: return "\(magnitude)° right"
        }
    }
}
