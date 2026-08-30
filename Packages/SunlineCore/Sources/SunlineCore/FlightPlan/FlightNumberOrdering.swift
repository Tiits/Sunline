import Foundation

/// Human ordering for commercial flight identifiers like `LX19`, `LX154`, `BA2490`.
///
/// A plain string compare is wrong here: it sorts `LX154` *before* `LX19`, because it
/// reaches `'1' < '9'` at the third character and stops. A crew reads a schedule
/// numerically, so this splits each identifier into an airline prefix (compared as
/// text) and a trailing flight number (compared as an integer), giving
/// `LX19 < LX39 < LX41 < LX154 < LX283`.
///
/// It never assumes the shape holds. An identifier with no trailing digits — a plan
/// name, a bare `Flight` fallback — has no number and orders by prefix alone; a digit
/// run too long to fit an `Int` is treated as "no number" rather than crashing. The
/// result is a **total** order (ties fall back to a full case-insensitive compare), so
/// it is a valid `sorted(by:)` predicate.
public enum FlightNumberOrdering {

    /// Split `LX154` into (`LX`, 154): the number is the trailing run of ASCII digits,
    /// the prefix is everything before it. No trailing digits ⇒ `number == nil` and the
    /// whole string is the prefix. A digit run that overflows `Int` also yields `nil`.
    static func split(_ identifier: String) -> (prefix: Substring, number: Int?) {
        var boundary = identifier.endIndex
        while boundary > identifier.startIndex {
            let previous = identifier.index(before: boundary)
            let character = identifier[previous]
            guard character.isASCII, character.isNumber else { break }
            boundary = previous
        }
        let digits = identifier[boundary...]
        let number = digits.isEmpty ? nil : Int(digits)
        return (identifier[..<boundary], number)
    }

    /// Order two flight identifiers: airline prefix as text, then flight number as an
    /// integer. A prefix with no number sorts before the same prefix with one
    /// (`LX` before `LX19`); an identical prefix and number tie-break on the raw string
    /// so leading-zero variants stay deterministic.
    public static func compare(_ a: String, _ b: String) -> ComparisonResult {
        let (aPrefix, aNumber) = split(a)
        let (bPrefix, bNumber) = split(b)

        let prefixOrder = String(aPrefix).caseInsensitiveCompare(String(bPrefix))
        guard prefixOrder == .orderedSame else { return prefixOrder }

        switch (aNumber, bNumber) {
        case let (lhs?, rhs?) where lhs != rhs:
            return lhs < rhs ? .orderedAscending : .orderedDescending
        case (nil, .some):
            return .orderedAscending
        case (.some, nil):
            return .orderedDescending
        default:
            // Equal numbers, or both unnumbered: fall back to the raw strings so the
            // order stays total (and stable across leading-zero spellings).
            return a.caseInsensitiveCompare(b)
        }
    }
}
