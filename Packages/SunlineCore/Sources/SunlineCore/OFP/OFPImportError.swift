import Foundation

/// Errors raised while parsing OFP positioned text into raw waypoint rows.
///
/// Part 1 is deliberately faithful: it reports what it cannot make sense of
/// rather than guessing. Reconciliation (decoding oceanic designators, resolving
/// terminals, dead reckoning) is Part 2 and lives elsewhere.
public enum OFPParseError: Error, Equatable, CustomStringConvertible {
    /// No "Main Route" table could be located (no `DEP:`/`ARR:` bracket).
    case mainRouteNotFound
    /// The Main Route column-header row was not found, so no column bands could
    /// be derived.
    case columnHeaderNotFound

    public var description: String {
        switch self {
        case .mainRouteNotFound:
            return "Main Route table not found (missing DEP:/ARR: bracket)"
        case .columnHeaderNotFound:
            return "Main Route column-header row (AWY/MT/.../POSITION/TTM) not found"
        }
    }
}
