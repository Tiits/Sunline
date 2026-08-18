import Foundation

/// Parses a raw route description into a ``FlightPlan``.
public protocol FlightPlanParser: Sendable {
    /// Parse `text` into a flight plan.
    ///
    /// - Throws: ``SunlineCoreError/invalidFlightPlan(reason:)`` when the input
    ///   is malformed.
    func parse(_ text: String) throws -> FlightPlan
}

/// Parses the app's line-based flight-plan text format.
public struct TextFlightPlanParser: FlightPlanParser {
    public init() {}

    public func parse(_ text: String) throws -> FlightPlan {
        // TODO: implement the line-based flight-plan format parser.
        throw SunlineCoreError.notImplemented
    }
}
