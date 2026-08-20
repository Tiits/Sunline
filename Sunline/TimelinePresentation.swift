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

    /// A flight level string from a pressure altitude in metres, e.g. `FL270`.
    static func flightLevel(altitudeInMeters: Double) -> String {
        let level =
            altitudeInMeters / VerticalState.metersPerFoot / VerticalState.feetPerFlightLevel
        return "FL\(Int(level.rounded()))"
    }

    /// `51.84°N 25.19°W` — two decimals with hemisphere suffixes.
    static func coordinate(_ c: Coordinate) -> String {
        String(
            format: "%.2f°%@ %.2f°%@",
            abs(c.latitude), c.latitude >= 0 ? "N" : "S",
            abs(c.longitude), c.longitude >= 0 ? "E" : "W")
    }
}

/// The Sun's bearing relative to the aircraft track, expressed the way a crew reads
/// it: a magnitude and a side, rather than a raw `0..<360` clock angle.
///
/// Relative bearing is measured clockwise from the nose (0 = dead ahead, 90 = right
/// wing, 180 = astern, 270 = left wing). Anything past 180° is more naturally read as
/// a turn to the left: 217.8° becomes "142° left".
struct RelativeSide {
    enum Side { case ahead, astern, left, right }
    let side: Side
    /// Degrees off the nose toward `side`, `0...180`.
    let magnitude: Int
    /// The raw relative bearing, `0..<360`, for the dial.
    let bearingDegrees: Double

    init(relativeBearing: Double) {
        let r = relativeBearing.truncatingRemainder(dividingBy: 360)
        let normalized = r < 0 ? r + 360 : r
        self.bearingDegrees = normalized
        let rounded = normalized.rounded()
        switch rounded {
        case 0, 360:
            side = .ahead
            magnitude = 0
        case 180:
            side = .astern
            magnitude = 180
        case ..<180:
            side = .right
            magnitude = Int(rounded)
        default:
            side = .left
            magnitude = Int((360 - normalized).rounded())
        }
    }

    /// "142° left", "13° right", "dead ahead", "astern".
    var label: String {
        switch side {
        case .ahead: return "dead ahead"
        case .astern: return "astern"
        case .left: return "\(magnitude)° left"
        case .right: return "\(magnitude)° right"
        }
    }
}
