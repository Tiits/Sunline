import Foundation

/// Turns a faithful Part-1 ``OFPRawDocument`` into a resolved
/// ``OFPReconciledDocument``: it decodes the oceanic designators, resolves the two
/// terminals, and reclassifies the ground rows. It does **not** dead-reckon —
/// named fixes with no printed coordinate stay unresolved, and the plan built from
/// the result keeps its gaps (that is Part 2b).
///
/// Nothing here guesses. A designator that will not decode, a match whose distance
/// or digits disagree, or a destination the airport table does not know all raise
/// ``OFPReconcileError`` rather than emitting a plausible wrong point.
public struct OFPReconciler {

    private let geodesy = SphericalGeodesy()

    /// Tolerance for the oceanic leg-distance cross-check, in nautical miles.
    ///
    /// A correct decode sits well inside this; a wrong positional match is off by
    /// at least half a degree — ≥ ~19 nm at these latitudes — so 2.0 nm separates
    /// the two with a wide margin. It is derived, not round. The worst correct
    /// residual measured across the four LX19 designators (both neighbour legs,
    /// through the shipped `SphericalGeodesy`) is 1.01 nm, on the 376 nm
    /// 5130N→EXIT1 leg — that is 0.27 %, inside the budget of the Geo module's own
    /// 0.218 % sphere-versus-WGS84 distance floor (`GeoTests`) applied to the leg
    /// (≈ 0.82 nm) plus the ±0.5 nm from the printed leg distances being whole
    /// nautical miles (≈ 1.3 nm total). 2.0 nm clears that worst-case budget with
    /// headroom while still failing an actual mismatch by roughly an order of
    /// magnitude.
    public static let oceanicLegToleranceNauticalMiles = 2.0

    private static let metersPerNauticalMile = UnresolvedGap.metersPerNauticalMile

    public init() {}

    /// Reconcile `raw` into a resolved document, resolving the destination through
    /// `resolver`.
    public func reconcile(
        _ raw: OFPRawDocument, resolver: some AirportResolver
    ) throws -> OFPReconciledDocument {
        var rows = raw.waypoints.map(Self.initialRow(from:))

        try resolveDepartureTerminal(&rows, header: raw.header)
        try resolveArrivalTerminal(&rows, header: raw.header, resolver: resolver)
        try decodeOceanicDesignators(&rows, routeSummary: raw.routeSummary)

        return OFPReconciledDocument(
            header: raw.header,
            waypoints: rows,
            routeSummary: raw.routeSummary,
            atcFlightPlan: raw.atcFlightPlan)
    }

    // MARK: - Row seed

    /// Copy a raw row's fields, reclassifying a blank flight level to `GND` — the
    /// only rows the OFP leaves blank are on the ground, so a blank *is* `GND`.
    private static func initialRow(from raw: OFPRawWaypointRow) -> OFPReconciledWaypointRow {
        OFPReconciledWaypointRow(
            seq: raw.seq,
            ident: raw.ident,
            airwayRaw: raw.airwayRaw,
            fullnameRaw: raw.fullnameRaw,
            firRaw: raw.firRaw,
            legDistanceNm: raw.legDistanceNm,
            inboundTrackDeg: raw.inboundTrackDeg,
            flightLevel: raw.flightLevel ?? "GND",
            fieldElevationFt: nil,
            ttmRaw: raw.ttmRaw,
            elapsedMinutes: raw.elapsedMinutes,
            latitude: raw.latitude,
            longitude: raw.longitude,
            rawCoordinates: raw.rawCoordinates,
            sourcePage: raw.sourcePage,
            coordinateProvenance: .imported)
    }

    // MARK: - Terminals

    /// The departure terminal comes from the OFP's own page-1 airport box, carried
    /// on the header. Every departure-airport row (the off-block stub and the
    /// runway) takes that printed coordinate, field elevation, and `GND`.
    private func resolveDepartureTerminal(
        _ rows: inout [OFPReconciledWaypointRow], header: OFPRawHeader
    ) throws {
        guard let icao = header.departureIcao else { return }
        guard let latitude = header.departureLatitude, let longitude = header.departureLongitude
        else { throw OFPReconcileError.missingDepartureCoordinate }
        let raw = header.departureRawCoordinates?.replacingOccurrences(of: " ", with: "")
        for index in rows.indices where rows[index].ident.hasPrefix(icao) {
            rows[index].flightLevel = "GND"
            rows[index].fieldElevationFt = header.departureFieldElevationFt
            rows[index].latitude = latitude
            rows[index].longitude = longitude
            rows[index].rawCoordinates = raw
            rows[index].coordinateProvenance = .imported
        }
    }

    /// The destination is named by ICAO only, so its position is looked up. Every
    /// arrival-airport row takes the field elevation and `GND`; only the arrival
    /// *runway* row — the last airborne row, the airborne window's end — takes the
    /// coordinate (`.derived`, since it is not printed in the OFP). The on-block
    /// gate stub keeps its null coordinate.
    private func resolveArrivalTerminal(
        _ rows: inout [OFPReconciledWaypointRow], header: OFPRawHeader,
        resolver: some AirportResolver
    ) throws {
        guard let icao = header.arrivalIcao else { throw OFPReconcileError.missingArrivalICAO }
        guard let record = resolver.airport(icao: icao) else {
            throw OFPReconcileError.arrivalAirportUnknown(icao: icao)
        }
        let runwayIndex = rows.lastIndex(where: { $0.ttmRaw != nil })
        for index in rows.indices where rows[index].ident.hasPrefix(icao) {
            rows[index].flightLevel = "GND"
            rows[index].fieldElevationFt = record.elevationFeet
            if index == runwayIndex {
                rows[index].latitude = record.coordinate.latitude
                rows[index].longitude = record.coordinate.longitude
                rows[index].rawCoordinates = nil  // not printed in the OFP; do not fabricate one
                rows[index].coordinateProvenance = .derived
            }
        }
    }

    // MARK: - Oceanic designators

    /// Decode the abbreviated oceanic rows against the Route Summary's spelled-out
    /// designators, matched by sequence and guarded three independent ways: equal
    /// counts, digit agreement between the shorthand and the full form, and the
    /// decoded point's distance to a resolved neighbour against the printed leg.
    private func decodeOceanicDesignators(
        _ rows: inout [OFPReconciledWaypointRow], routeSummary: [String]
    ) throws {
        let abbreviatedIndices = rows.indices.filter {
            rows[$0].coordinate == nil && OceanicDesignator.parseAbbreviation(rows[$0].ident) != nil
        }
        let fullDesignators =
            routeSummary
            .flatMap { $0.split(whereSeparator: { $0 == " " }).map(String.init) }
            .filter { OceanicDesignator.decode($0) != nil }

        guard abbreviatedIndices.count == fullDesignators.count else {
            throw OFPReconcileError.oceanicCountMismatch(
                tableCount: abbreviatedIndices.count, routeSummaryCount: fullDesignators.count)
        }

        // Match by sequence, decode, and check the shorthand's own digits.
        for (index, designator) in zip(abbreviatedIndices, fullDesignators) {
            guard let coordinate = OceanicDesignator.decode(designator) else { continue }
            if OceanicDesignator.abbreviationAgrees(rows[index].ident, with: coordinate) == false {
                throw OFPReconcileError.oceanicDigitMismatch(
                    abbreviation: rows[index].ident, designator: designator)
            }
            rows[index].fullnameRaw = designator
            rows[index].latitude = coordinate.latitude
            rows[index].longitude = coordinate.longitude
            rows[index].rawCoordinates = OceanicDesignator.encodeOFPString(coordinate)
            rows[index].coordinateProvenance = .derived
        }

        // With every oceanic point placed, verify each against the OFP's printed
        // leg distances to an adjacent resolved neighbour — the guard that turns a
        // silent wrong pairing into a loud failure.
        for index in abbreviatedIndices {
            try verifyLegDistances(rows, at: index)
        }
    }

    /// Cross-check the decoded point at `index` against its neighbours' printed leg
    /// distances (the leg into it from a resolved predecessor, and the leg out of
    /// it to a resolved successor), throwing if either disagrees beyond tolerance.
    private func verifyLegDistances(_ rows: [OFPReconciledWaypointRow], at index: Int) throws {
        guard let here = rows[index].coordinate else { return }

        func check(neighbour neighbourIndex: Int, printed: Int?) throws {
            guard rows.indices.contains(neighbourIndex),
                let neighbour = rows[neighbourIndex].coordinate, let printed
            else { return }
            let meters = geodesy.distance(from: neighbour, to: here)
            let computed = meters / Self.metersPerNauticalMile
            if abs(computed - Double(printed)) > Self.oceanicLegToleranceNauticalMiles {
                throw OFPReconcileError.oceanicLegMismatch(
                    designator: rows[index].fullnameRaw ?? rows[index].ident,
                    fromIdentifier: rows[neighbourIndex].ident,
                    computedNauticalMiles: computed, printedNauticalMiles: printed)
            }
        }

        // The leg into this row is this row's own DIST; the leg out of it is the
        // successor's DIST.
        try check(neighbour: index - 1, printed: rows[index].legDistanceNm)
        try check(neighbour: index + 1, printed: rows[safe: index + 1]?.legDistanceNm)
    }
}

extension Array {
    /// Bounds-checked subscript, `nil` out of range.
    fileprivate subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
