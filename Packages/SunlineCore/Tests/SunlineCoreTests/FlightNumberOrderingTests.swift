import Foundation
import Testing

@testable import SunlineCore

/// `FlightNumberOrdering` compares the airline prefix as text and the trailing flight
/// number as an integer, so a schedule sorts the way a crew reads it — and never
/// crashes on an identifier that isn't shaped like a flight number.
@Suite("FlightNumberOrdering")
struct FlightNumberOrderingTests {

    /// The reported bug: a lexicographic sort puts `LX154` before `LX19`. The numeric
    /// compare must order the whole set ascending by flight number.
    @Test func sortsFlightNumbersNumerically() {
        let input = ["LX154", "LX19", "LX283", "LX41", "LX39"]
        let sorted = input.sorted { FlightNumberOrdering.compare($0, $1) == .orderedAscending }
        #expect(sorted == ["LX19", "LX39", "LX41", "LX154", "LX283"])
    }

    /// Different airline prefixes order by the prefix first, case-insensitively.
    @Test func ordersByPrefixBeforeNumber() {
        #expect(FlightNumberOrdering.compare("BA2490", "LX19") == .orderedAscending)
        #expect(FlightNumberOrdering.compare("lx19", "LX154") == .orderedAscending)
        #expect(FlightNumberOrdering.compare("LX19", "lx19") == .orderedSame)
    }

    /// A missing or non-numeric suffix must be handled without crashing: it simply has
    /// no number and orders by prefix, sitting before the same prefix carrying a number.
    @Test func handlesMissingOrNonNumericSuffix() {
        #expect(FlightNumberOrdering.compare("Flight", "LX19") == .orderedAscending)
        #expect(FlightNumberOrdering.compare("LX", "LX19") == .orderedAscending)
        #expect(FlightNumberOrdering.compare("Flight", "Flight") == .orderedSame)
        // A pure-number identifier has an empty prefix and still compares numerically.
        #expect(FlightNumberOrdering.compare("19", "154") == .orderedAscending)
    }

    /// A digit run too long to fit an `Int` degrades to "no number" instead of trapping,
    /// and the comparator still returns a deterministic order.
    @Test func longDigitRunDoesNotCrash() {
        let overflowing = "LX" + String(repeating: "9", count: 40)
        let order = FlightNumberOrdering.compare(overflowing, "LX19")
        #expect(order != .orderedSame)
        // Whatever the direction, it must be a strict, self-consistent ordering.
        #expect(FlightNumberOrdering.compare("LX19", overflowing) == inverse(order))
    }

    /// The comparator is a total, strict-weak ordering: reversing the operands reverses
    /// the result for every pair (the property `sorted(by:)` relies on).
    @Test func isAntisymmetric() {
        let ids = ["LX19", "LX154", "BA2490", "Flight", "LX", "lx19", "19"]
        for a in ids {
            for b in ids {
                #expect(
                    FlightNumberOrdering.compare(a, b)
                        == inverse(FlightNumberOrdering.compare(b, a)))
            }
        }
    }

    private func inverse(_ order: ComparisonResult) -> ComparisonResult {
        switch order {
        case .orderedAscending: return .orderedDescending
        case .orderedDescending: return .orderedAscending
        case .orderedSame: return .orderedSame
        }
    }
}
