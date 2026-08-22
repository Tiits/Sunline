import Foundation

/// Errors raised while reconciling faithful raw OFP rows into a resolved document.
///
/// Reconciliation refuses to guess: where it cannot decode a designator, verify a
/// match, or resolve a terminal, it fails loudly rather than emitting a plausible
/// wrong point. Every case names what could not be reconciled and why.
public enum OFPReconcileError: Error, Equatable, CustomStringConvertible {
    /// The Main Route table and the Route Summary disagree on how many oceanic
    /// designators the crossing has — the two sequences cannot be aligned.
    case oceanicCountMismatch(tableCount: Int, routeSummaryCount: Int)

    /// A decoded oceanic point's distance to an adjacent resolved waypoint
    /// disagrees with the OFP's own printed leg distance beyond tolerance — the
    /// positional match is almost certainly wrong.
    case oceanicLegMismatch(
        designator: String, fromIdentifier: String,
        computedNauticalMiles: Double, printedNauticalMiles: Int)

    /// An abbreviated table designator's own digits contradict the full
    /// designator it was matched to (wrong degrees, hemisphere, or half-degree
    /// flag) — a positional misalignment caught before it becomes a coordinate.
    case oceanicDigitMismatch(abbreviation: String, designator: String)

    /// The header carries no departure coordinate, so the departure terminal — the
    /// first airborne row — cannot be resolved.
    case missingDepartureCoordinate

    /// The header carries no arrival ICAO, so the destination cannot be looked up.
    case missingArrivalICAO

    /// The arrival ICAO is absent from the airport table. The eventual import UI
    /// should let the user supply the coordinate by hand — the model already
    /// carries `.userEntered` provenance for exactly this — rather than failing.
    case arrivalAirportUnknown(icao: String)

    public var description: String {
        switch self {
        case .oceanicCountMismatch(let table, let summary):
            return
                "oceanic designator count mismatch: Main Route has \(table), Route Summary has \(summary)"
        case .oceanicLegMismatch(let designator, let from, let computed, let printed):
            return
                "oceanic decode \(designator): \(from)→\(designator) computes \(String(format: "%.2f", computed)) nm vs printed \(printed) nm"
        case .oceanicDigitMismatch(let abbreviation, let designator):
            return
                "oceanic designator digits disagree: table \(abbreviation) vs Route Summary \(designator)"
        case .missingDepartureCoordinate:
            return "no departure coordinate in the OFP header"
        case .missingArrivalICAO:
            return "no arrival ICAO in the OFP header"
        case .arrivalAirportUnknown(let icao):
            return "arrival airport \(icao) not found in the airport table"
        }
    }
}
