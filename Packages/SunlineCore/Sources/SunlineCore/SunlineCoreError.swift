import Foundation

/// Errors surfaced by the SunlineCore domain layer.
public enum SunlineCoreError: Error, Sendable, Equatable {
    /// A code path that is defined but not yet implemented.
    case notImplemented

    /// The supplied flight-plan text could not be parsed.
    case invalidFlightPlan(reason: String)
}
