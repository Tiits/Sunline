import Foundation

/// Builds a ``FlightPlan`` from a reconciled OFP document.
///
/// The airborne window runs **runway to runway**: rows with a printed TTM (the
/// departure runway at `0.00` through the arrival runway) become waypoints; the
/// null-TTM gate stubs are dropped, since taxi is not modelled. Each row maps to a
/// ``Waypoint`` carrying its coordinate (or none, for a still-unresolved fix), its
/// cumulative elapsed time, its vertical state, and its dead-reckoning hints, with
/// the coordinate's provenance — `.imported` for a printed point, `.derived` for a
/// decoded oceanic point or the looked-up destination.
public enum OFPFlightPlanBuilder {

    /// Build the plan, anchored at `takeoff` (elapsed 0 = brake release).
    ///
    /// - Throws: any ``FlightPlanError`` the constructed waypoints violate.
    public static func flightPlan(
        from document: OFPReconciledDocument, takeoff: Date, name: String? = nil
    ) throws -> FlightPlan {
        let waypoints = document.waypoints.compactMap { row -> Waypoint? in
            guard row.ttmRaw != nil, let minutes = row.elapsedMinutes else { return nil }
            return Waypoint(
                identifier: row.ident,
                coordinate: row.coordinate,
                elapsed: Double(minutes) * 60.0,
                vertical: verticalState(row),
                legDistanceInMeters: row.legDistanceNm.map {
                    Double($0) * UnresolvedGap.metersPerNauticalMile
                },
                inboundTrackDegrees: row.inboundTrackDeg.map(Double.init),
                inboundLegIsProcedure: OFPProcedureLeg.isProcedure(row.airwayRaw),
                provenance: WaypointProvenance(coordinate: row.coordinateProvenance))
        }
        return try FlightPlan(name: name, anchor: takeoff, waypoints: waypoints)
    }

    /// The import path's finished plan: ``flightPlan(from:takeoff:name:)`` then
    /// dead reckoning (Part 2b), returning the resolved plan and the per-run
    /// ``DeadReckoningReport``. Coordinate-less fixes are filled with
    /// ``Provenance/derived`` provenance, so a later OFP release merges against an
    /// edited plan rather than overwriting the reckoned points; the report carries the
    /// per-gap closure error and confidence for the UI. Callers that want the raw,
    /// gap-carrying plan (to show the before/after, or to dead-reckon on their own
    /// terms) use ``flightPlan(from:takeoff:name:)`` directly.
    public static func deadReckonedFlightPlan(
        from document: OFPReconciledDocument, takeoff: Date, name: String? = nil,
        reckoner: DeadReckoner = DeadReckoner()
    ) throws -> (plan: FlightPlan, report: DeadReckoningReport) {
        let plan = try flightPlan(from: document, takeoff: takeoff, name: name)
        return try reckoner.resolve(plan)
    }

    /// The takeoff instant suggested by the header: the **scheduled** off-block
    /// clock plus the planned taxi-out, on the flight-plan date. The OFP carries
    /// three disagreeing time bases (scheduled, estimated, ATC); this uses the
    /// scheduled one and leaves the others visible on the header rather than hiding
    /// the disagreement. The plan's anchor is otherwise a caller input — a
    /// departure delay is a re-anchor, not a re-import.
    ///
    /// - Returns: the takeoff `Date` (UTC), or `nil` if the header lacks the date,
    ///   the scheduled off-block, or the taxi-out, or any is malformed.
    public static func suggestedTakeoff(from header: OFPRawHeader) -> Date? {
        guard
            let dateRaw = header.dateRaw,
            let (year, month, day) = parseDate(dateRaw),
            let offBlock = header.scheduledBlock?.off,
            let (hour, minute) = parseClock(offBlock),
            let taxiRaw = header.taxiOutRaw,
            let taxiMinutes = OFPFieldScalars.ttmMinutes(taxiRaw)
        else { return nil }
        var components = DateComponents()
        components.year = year
        components.month = month
        components.day = day
        components.hour = hour
        components.minute = minute
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        guard let offBlockDate = calendar.date(from: components) else { return nil }
        return offBlockDate.addingTimeInterval(Double(taxiMinutes) * 60.0)
    }

    // MARK: - Private

    private static func verticalState(_ row: OFPReconciledWaypointRow) -> VerticalState {
        switch row.flightLevel {
        case "GND":
            return .ground(
                elevationInMeters: Double(row.fieldElevationFt ?? 0) * VerticalState.metersPerFoot)
        case "CLB":
            return .climbing
        case "DSC":
            return .descending
        default:  // FLxxx
            return .level(Int(row.flightLevel.dropFirst(2)) ?? 0)
        }
    }

    /// Parse an OFP page-header date like `18Aug26` into (year, month, day).
    private static func parseDate(_ raw: String) -> (year: Int, month: Int, day: Int)? {
        let months = [
            "JAN": 1, "FEB": 2, "MAR": 3, "APR": 4, "MAY": 5, "JUN": 6,
            "JUL": 7, "AUG": 8, "SEP": 9, "OCT": 10, "NOV": 11, "DEC": 12,
        ]
        guard
            let match = firstMatch(raw.uppercased(), #"^(\d{2})([A-Z]{3})(\d{2})$"#),
            let day = Int(match[1]), let month = months[match[2]], let shortYear = Int(match[3])
        else { return nil }
        return (2000 + shortYear, month, day)
    }

    /// Parse an OFP clock like `01.45z` into (hour, minute).
    private static func parseClock(_ raw: String) -> (hour: Int, minute: Int)? {
        guard
            let match = firstMatch(raw.uppercased(), #"^(\d{2})\.(\d{2})Z?$"#),
            let hour = Int(match[1]), let minute = Int(match[2]),
            (0..<24).contains(hour), (0..<60).contains(minute)
        else { return nil }
        return (hour, minute)
    }

    private static func firstMatch(_ text: String, _ pattern: String) -> [String]? {
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return nil }
        let range = NSRange(text.startIndex..., in: text)
        guard let match = regex.firstMatch(in: text, range: range) else { return nil }
        var groups: [String] = []
        for i in 0..<match.numberOfRanges {
            guard let r = Range(match.range(at: i), in: text) else { return nil }
            groups.append(String(text[r]))
        }
        return groups
    }
}
