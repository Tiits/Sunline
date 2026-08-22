import Foundation
import Testing

@testable import SunlineCore

/// Validation of OFP reconciliation (Part 2a): turning the faithful Part-1 raw
/// rows into a resolved document and a `FlightPlan`, with no dead reckoning.
///
/// Two acceptance levels, both against committed oracles and both end-to-end from
/// the positioned-text fixture (which was itself produced from the real PDF):
///
/// - the reconciled document matches `lx19_ewr_zrh.json` **field-for-field, with
///   zero differences** — the fixture was corrected to the current document, so a
///   standing difference set is not needed and any difference is now a real
///   regression; and
/// - the event finder over the reconstructed plan reproduces the **byte-identical**
///   LX19 acceptance string — PDF in, correct answer out.
@Suite("OFP reconciliation")
struct OFPReconciliationTests {

    // MARK: - Fixtures and pipeline

    private static func fixtureURL(_ name: String, _ ext: String) -> URL {
        Bundle.module.url(forResource: name, withExtension: ext, subdirectory: "Fixtures")
            ?? Bundle.module.url(forResource: name, withExtension: ext)
            ?? { fatalError("\(name).\(ext) not found in test bundle") }()
    }

    private static let positioned: PositionedDocument = {
        let url = fixtureURL("lx19_ofp.postext", "json")
        // swift-format-ignore
        return try! JSONDecoder().decode(PositionedDocument.self, from: try! Data(contentsOf: url))
    }()

    private static let raw: OFPRawDocument = {
        // swift-format-ignore
        return try! OFPParser.parse(positioned)
    }()

    /// The reconciled document produced from the parser output, through the real
    /// bundled airport table — the same path a real import would take.
    private static let reconciled: OFPReconciledDocument = {
        // swift-format-ignore
        return try! OFPReconciler().reconcile(raw, resolver: BundledAirportTable())
    }()

    // The committed reconciled oracle, decoded into the same row type.
    private struct Oracle: Decodable { let waypoints: [OFPReconciledWaypointRow] }
    private static let oracle: [OFPReconciledWaypointRow] = {
        let url = fixtureURL("lx19_ewr_zrh", "json")
        // swift-format-ignore
        return try! JSONDecoder().decode(Oracle.self, from: try! Data(contentsOf: url)).waypoints
    }()

    // MARK: - Field-for-field acceptance (zero differences)

    /// Every transcription field, both sides. `coordinateProvenance` is not an OFP
    /// field (it is not in the JSON) and is excluded; everything printed or
    /// resolved must match.
    private func fieldDifferences(
        _ produced: OFPReconciledWaypointRow, _ oracle: OFPReconciledWaypointRow
    ) -> [String] {
        var diffs: [String] = []
        func c(_ name: String, _ a: AnyHashable?, _ b: AnyHashable?) {
            if a != b { diffs.append(name) }
        }
        c("ident", produced.ident, oracle.ident)
        c("airwayRaw", produced.airwayRaw, oracle.airwayRaw)
        c("fullnameRaw", produced.fullnameRaw, oracle.fullnameRaw)
        c("firRaw", produced.firRaw, oracle.firRaw)
        c("legDistanceNm", produced.legDistanceNm, oracle.legDistanceNm)
        c("inboundTrackDeg", produced.inboundTrackDeg, oracle.inboundTrackDeg)
        c("flightLevel", produced.flightLevel, oracle.flightLevel)
        c("fieldElevationFt", produced.fieldElevationFt, oracle.fieldElevationFt)
        c("ttmRaw", produced.ttmRaw, oracle.ttmRaw)
        c("elapsedMinutes", produced.elapsedMinutes, oracle.elapsedMinutes)
        c("latitude", produced.latitude, oracle.latitude)
        c("longitude", produced.longitude, oracle.longitude)
        c("rawCoordinates", produced.rawCoordinates, oracle.rawCoordinates)
        c("sourcePage", produced.sourcePage, oracle.sourcePage)
        return diffs
    }

    @Test("The reconciled document matches the committed fixture field-for-field, zero differences")
    func matchesFixtureExactly() {
        #expect(Self.reconciled.waypoints.count == Self.oracle.count)
        var differences: [String] = []
        for (produced, oracle) in zip(Self.reconciled.waypoints, Self.oracle) {
            #expect(produced.seq == oracle.seq)
            differences += fieldDifferences(produced, oracle).map { "\(oracle.seq).\($0)" }
        }
        #expect(differences.isEmpty, "unexpected reconciliation differences: \(differences)")
    }

    // MARK: - Oceanic decode: the four in the route, resolved and provenanced

    @Test("The four oceanic designators are decoded to the Route Summary points")
    func oceanicDesignatorsDecoded() {
        let byIdent = Dictionary(
            Self.reconciled.waypoints.map { ($0.ident, $0) }, uniquingKeysWith: { a, _ in a })
        let expected: [String: (String, Double, Double, String)] = [
            "H4750": ("4730N05000W", 47.5, -50.0, "N4730.0W05000.0"),
            "4940N": ("49N040W", 49.0, -40.0, "N4900.0W04000.0"),
            "5130N": ("51N030W", 51.0, -30.0, "N5100.0W03000.0"),
            "H5220": ("5230N02000W", 52.5, -20.0, "N5230.0W02000.0"),
        ]
        for (ident, (designator, lat, lon, rawCoordinates)) in expected {
            let row = byIdent[ident]
            #expect(row?.fullnameRaw == designator)
            #expect(row?.latitude == lat)
            #expect(row?.longitude == lon)
            #expect(row?.rawCoordinates == rawCoordinates)
            // Decoded, not printed: derived provenance.
            #expect(row?.coordinateProvenance == .derived)
        }
    }

    // MARK: - Oceanic decode: the leg-distance guard, measured

    @Test("Each decoded oceanic point agrees with the OFP's printed leg distances")
    func oceanicLegDistancesAgree() {
        let geodesy = SphericalGeodesy()
        let rows = Self.reconciled.waypoints
        let nm = UnresolvedGap.metersPerNauticalMile
        var worst = 0.0
        print("[OFPReconciliation] oceanic leg cross-check:")
        for index in rows.indices
        where OceanicDesignator.parseAbbreviation(rows[index].ident) != nil {
            func report(_ neighbour: Int, _ printed: Int?) {
                guard rows.indices.contains(neighbour), let here = rows[index].coordinate,
                    let there = rows[neighbour].coordinate, let printed
                else { return }
                let computed = geodesy.distance(from: there, to: here) / nm
                worst = max(worst, abs(computed - Double(printed)))
                print(
                    "  \(rows[neighbour].ident.padding(toLength: 7, withPad: " ", startingAt: 0))"
                        + "→ \(rows[index].ident)  printed \(printed)  "
                        + "computed \(String(format: "%.2f", computed))")
            }
            report(index - 1, rows[index].legDistanceNm)
            report(
                index + 1, rows.indices.contains(index + 1) ? rows[index + 1].legDistanceNm : nil)
        }
        print("[OFPReconciliation]   worst residual = \(String(format: "%.2f", worst)) nm")
        // Measured floor 1.01 nm (on the 376 nm 5130N→EXIT1 leg); the guard
        // tolerance sits at 2.0 nm (see OFPReconciler.oceanicLegToleranceNauticalMiles
        // for the derivation). The tight bound below sits just above the measured
        // floor to catch a decode drift long before it reaches the throw threshold.
        #expect(worst < OFPReconciler.oceanicLegToleranceNauticalMiles)
        #expect(worst < 1.1)
    }

    // MARK: - Terminals and ground reclassification

    @Test("Both terminals are resolved and the ground rows are reclassified to GND")
    func terminalsResolvedAndGrounded() {
        let rows = Self.reconciled.waypoints
        func row(_ seq: Int) -> OFPReconciledWaypointRow { rows.first { $0.seq == seq }! }

        // Departure: both KEWR rows carry the header's printed page-1 coordinate.
        for seq in [1, 2] {
            #expect(row(seq).flightLevel == "GND")
            #expect(row(seq).fieldElevationFt == 18)
            #expect(row(seq).latitude == 40.6917)
            #expect(row(seq).longitude == -74.1683)
            #expect(row(seq).rawCoordinates == "N4041.5W07410.1")
            #expect(row(seq).coordinateProvenance == .imported)  // printed in the OFP
        }
        // Arrival runway row: reclassified from DSC, resolved from the airport table.
        #expect(row(38).flightLevel == "GND")
        #expect(row(38).fieldElevationFt == 1417)
        #expect(row(38).latitude == 47.458056)
        #expect(row(38).coordinateProvenance == .derived)  // looked up, not printed
        #expect(row(38).rawCoordinates == nil)  // not printed; not fabricated
        // Arrival gate stub: GND + elevation but no coordinate (excluded from the plan).
        #expect(row(39).flightLevel == "GND")
        #expect(row(39).fieldElevationFt == 1417)
        #expect(row(39).latitude == nil)
    }

    // MARK: - Airport-table cross-check (OurAirports vs the AIP ARP)

    @Test("OurAirports LSZH is reported against the AIP ARP the fixture cites")
    func airportTableLSZHCrossCheck() {
        let record = try! #require(BundledAirportTable().airport(icao: "LSZH"))
        let aipARP = Coordinate(latitude: 47.4647, longitude: 8.5492)
        let separation =
            SphericalGeodesy().distance(from: record.coordinate, to: aipARP)
            / UnresolvedGap.metersPerNauticalMile
        print(
            "[OFPReconciliation] LSZH: OurAirports \(record.coordinate.latitude), "
                + "\(record.coordinate.longitude), \(record.elevationFeet ?? -1) ft  vs  "
                + "AIP ARP 47.4647, 8.5492, 1416 ft  (\(String(format: "%.2f", separation)) nm apart)"
        )
        // The two sources genuinely differ. Report, don't pick: this is used only
        // for the arrival terminal, on the ground at the flight's end, where the
        // horizon dip is zero — so it cannot move any event time (proven by the
        // byte-identical acceptance string below).
        #expect(record.elevationFeet == 1417)  // AIP cites 1416
        #expect(separation > 0.3 && separation < 0.5)  // ~0.4 nm
    }

    // MARK: - Reconstructed-plan gap bounds (the 2b baseline)

    @Test("The reconstructed plan reports the known unresolved-gap bounds")
    func reconstructedGapBounds() throws {
        let plan = try Self.builtPlan()
        let gaps = plan.unresolvedGaps()
        func gap(_ id: String) -> UnresolvedGap { gaps.first { $0.id == id }! }

        let departure = gap("KEWR22R→TOC")
        let europe = gap("TOC#2→TOD#1")
        let arrival = gap("ETP6→LSZH14")
        print(
            "[OFPReconciliation] gap bounds (2b baseline): "
                + "departure \(String(format: "%.1f", departure.maxDeviationInNauticalMiles)) nm, "
                + "Europe \(String(format: "%.1f", europe.maxDeviationInNauticalMiles)) nm, "
                + "arrival \(String(format: "%.1f", arrival.maxDeviationInNauticalMiles)) nm")
        #expect(abs(departure.maxDeviationInNauticalMiles - 17.3) < 1.0)
        #expect(abs(europe.maxDeviationInNauticalMiles - 97.6) < 2.0)
        #expect(abs(arrival.maxDeviationInNauticalMiles - 22.1) < 2.0)
        #expect(departure.spannedIdentifiers == ["MERIT", "HFD", "PUT"])
        #expect(arrival.spannedIdentifiers == ["PEVIT", "BLM"])
    }

    // MARK: - End-to-end acceptance: PDF → the byte-identical answer

    /// The walking-skeleton string, identical to the one `SolarEventFinderTests`
    /// asserts off the hand-built fixture — reproduced here from the parser output
    /// through reconciliation, so the whole pipeline is proven, not just the plan.
    private static let expectedLX19Report =
        "SUNRISE 06:10:54Z ±29 s, 51.84N 25.19W, FL270, sun az 63.6, track 76.3, "
        + "relative 347.3, dh/dt 4.84e-03 deg/s, disc-crossing 109 s, "
        + "depression ±0.1248, floor 0.0160, gap 0.0000, total 0.1408"

    private static func builtPlan() throws -> FlightPlan {
        let takeoff = try #require(OFPFlightPlanBuilder.suggestedTakeoff(from: reconciled.header))
        return try OFPFlightPlanBuilder.flightPlan(from: reconciled, takeoff: takeoff, name: "LX19")
    }

    @Test("End-to-end: the reconstructed plan yields the byte-identical LX19 answer")
    func endToEndAcceptance() throws {
        // The takeoff derives from the header itself: scheduled off-block + taxi-out.
        let takeoff = try #require(
            OFPFlightPlanBuilder.suggestedTakeoff(from: Self.reconciled.header))
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let expectedTakeoff = utc.date(
            from: DateComponents(year: 2026, month: 8, day: 18, hour: 2, minute: 4, second: 0))!
        #expect(takeoff == expectedTakeoff)

        let plan = try OFPFlightPlanBuilder.flightPlan(
            from: Self.reconciled, takeoff: takeoff, name: "LX19")
        let rendered = SolarEventFinder().report(for: plan).formattedText
        print("[OFPReconciliation] end-to-end LX19 answer:\n\(rendered)")
        #expect(rendered == Self.expectedLX19Report)
    }

    // MARK: - Oceanic decoder: the general ICAO form (cases the fixture lacks)

    @Test("The oceanic decoder handles whole and half degrees in both hemispheres")
    func oceanicDecoderGeneralForm() {
        func decode(_ s: String) -> Coordinate? { OceanicDesignator.decode(s) }
        // The four the fixture does contain (whole + half, N/W).
        #expect(decode("49N040W") == Coordinate(latitude: 49, longitude: -40))
        #expect(decode("4730N05000W") == Coordinate(latitude: 47.5, longitude: -50))
        // The hemispheres and shapes the fixture does NOT contain.
        #expect(decode("30S150E") == Coordinate(latitude: -30, longitude: 150))
        #expect(decode("3330S15130E") == Coordinate(latitude: -33.5, longitude: 151.5))
        #expect(decode("6000N01000W") == Coordinate(latitude: 60, longitude: -10))
        // Arbitrary minutes (not a whole or half degree).
        #expect(decode("4815N02245W") == Coordinate(latitude: 48.25, longitude: -22.75))
        // Longitude ≥ 100° needs the 3-digit degree field — the deg+min form carries it.
        #expect(decode("1000N17959E") == Coordinate(latitude: 10, longitude: 179.9833))
        // Not designators.
        #expect(decode("MERIT") == nil)
        #expect(decode("N217B") == nil)
        #expect(decode("4730N0500W") == nil)  // malformed longitude field
    }

    @Test("Encoding a decoded designator round-trips to the OFP DDMM.M string")
    func oceanicEncodeRoundTrip() {
        func roundTrip(_ s: String) -> String? {
            OceanicDesignator.decode(s).map(OceanicDesignator.encodeOFPString)
        }
        #expect(roundTrip("4730N05000W") == "N4730.0W05000.0")
        #expect(roundTrip("49N040W") == "N4900.0W04000.0")
        #expect(roundTrip("3330S15130E") == "S3330.0E15130.0")
        #expect(roundTrip("4815N02245W") == "N4815.0W02245.0")
    }

    @Test("The abbreviation digit guard agrees with a correct match and rejects a wrong one")
    func abbreviationDigitGuard() {
        // Correct pairings from the route.
        #expect(
            OceanicDesignator.abbreviationAgrees(
                "H4750", with: Coordinate(latitude: 47.5, longitude: -50)) == true)
        #expect(
            OceanicDesignator.abbreviationAgrees(
                "5130N", with: Coordinate(latitude: 51, longitude: -30)) == true)
        // Wrong pairings: swap two of the four and the digits disagree.
        #expect(
            OceanicDesignator.abbreviationAgrees(
                "H4750", with: Coordinate(latitude: 49, longitude: -40)) == false)
        #expect(
            OceanicDesignator.abbreviationAgrees(
                "5130N", with: Coordinate(latitude: 52.5, longitude: -20)) == false)
        // A half-degree abbreviation must not accept a whole-degree point.
        #expect(
            OceanicDesignator.abbreviationAgrees(
                "H5100", with: Coordinate(latitude: 51, longitude: -0)) == false)
        // Not an abbreviation at all: nil, so the caller leans on the other guards.
        #expect(
            OceanicDesignator.abbreviationAgrees(
                "MERIT", with: Coordinate(latitude: 51, longitude: -30)) == nil)
    }

    // MARK: - The guards fail loudly (synthetic negatives)

    /// A minimal resolver that knows exactly the airports it is handed.
    private struct StubResolver: AirportResolver {
        let records: [String: AirportRecord]
        func airport(icao: String) -> AirportRecord? { records[icao] }
    }

    private func rawDocument(
        _ rows: [OFPRawWaypointRow], routeSummary: [String],
        departure: String? = "AAAA", arrival: String? = "ZZZZ"
    ) -> OFPRawDocument {
        OFPRawDocument(
            header: OFPRawHeader(
                departureIcao: departure, arrivalIcao: arrival,
                departureRawCoordinates: "N5000.0W03000.0",
                departureLatitude: 50, departureLongitude: -30, departureFieldElevationFt: 0),
            waypoints: rows, routeSummary: routeSummary)
    }

    private let zurich = StubResolver(records: [
        "ZZZZ": AirportRecord(
            icao: "ZZZZ", coordinate: Coordinate(latitude: 47, longitude: 8), elevationFeet: 1400)
    ])

    @Test("A count mismatch between the table and the Route Summary is rejected")
    func rejectsOceanicCountMismatch() {
        // One abbreviated oceanic row, but the Route Summary spells out none.
        let rows = [
            OFPRawWaypointRow(
                seq: 1, ident: "AAAA", flightLevel: nil, ttmRaw: "0.00", elapsedMinutes: 0),
            OFPRawWaypointRow(
                seq: 2, ident: "5130N", legDistanceNm: 100, flightLevel: "FL350", ttmRaw: "1.00",
                elapsedMinutes: 60),
            OFPRawWaypointRow(
                seq: 3, ident: "ZZZZ", flightLevel: nil, ttmRaw: "2.00", elapsedMinutes: 120),
        ]
        let doc = rawDocument(rows, routeSummary: ["AAAA DCT ZZZZ"])
        #expect(throws: OFPReconcileError.oceanicCountMismatch(tableCount: 1, routeSummaryCount: 0))
        {
            try OFPReconciler().reconcile(doc, resolver: zurich)
        }
    }

    @Test("A digit mismatch between the shorthand and the full form is rejected")
    func rejectsOceanicDigitMismatch() {
        // 5130N (51°N 030°W) matched against a full designator for a different point.
        let rows = [
            OFPRawWaypointRow(
                seq: 1, ident: "AAAA", flightLevel: nil, ttmRaw: "0.00", elapsedMinutes: 0),
            OFPRawWaypointRow(
                seq: 2, ident: "5130N", legDistanceNm: 100, flightLevel: "FL350", ttmRaw: "1.00",
                elapsedMinutes: 60),
            OFPRawWaypointRow(
                seq: 3, ident: "ZZZZ", flightLevel: nil, ttmRaw: "2.00", elapsedMinutes: 120),
        ]
        let doc = rawDocument(rows, routeSummary: ["AAAA 52N020W ZZZZ"])
        #expect(
            throws: OFPReconcileError.oceanicDigitMismatch(
                abbreviation: "5130N", designator: "52N020W")
        ) {
            try OFPReconciler().reconcile(doc, resolver: zurich)
        }
    }

    @Test("A decoded point whose leg distance disagrees with the print is rejected")
    func rejectsOceanicLegMismatch() throws {
        // Digit-consistent match (5130N ↔ 51N030W), but the printed leg from the
        // resolved predecessor is impossible for the decoded position.
        let rows = [
            OFPRawWaypointRow(
                seq: 1, ident: "AAAA", flightLevel: "FL350", ttmRaw: "0.00", elapsedMinutes: 0,
                latitude: 51, longitude: -25, rawCoordinates: "N5100.0W02500.0"),
            OFPRawWaypointRow(
                seq: 2, ident: "5130N", legDistanceNm: 5, flightLevel: "FL350", ttmRaw: "1.00",
                elapsedMinutes: 60),
            OFPRawWaypointRow(
                seq: 3, ident: "ZZZZ", flightLevel: nil, ttmRaw: "2.00", elapsedMinutes: 120),
        ]
        let doc = rawDocument(rows, routeSummary: ["AAAA 51N030W ZZZZ"])
        #expect {
            try OFPReconciler().reconcile(doc, resolver: zurich)
        } throws: { error in
            guard
                case .oceanicLegMismatch(let designator, _, _, let printed) = error
                    as? OFPReconcileError
            else { return false }
            return designator == "51N030W" && printed == 5
        }
    }

    @Test("An unknown destination airport is rejected with a specific error")
    func rejectsUnknownArrivalAirport() {
        let rows = [
            OFPRawWaypointRow(
                seq: 1, ident: "AAAA", flightLevel: nil, ttmRaw: "0.00", elapsedMinutes: 0),
            OFPRawWaypointRow(
                seq: 2, ident: "ZZZZ", flightLevel: nil, ttmRaw: "1.00", elapsedMinutes: 60),
        ]
        let doc = rawDocument(rows, routeSummary: ["AAAA DCT ZZZZ"])
        let empty = StubResolver(records: [:])
        #expect(throws: OFPReconcileError.arrivalAirportUnknown(icao: "ZZZZ")) {
            try OFPReconciler().reconcile(doc, resolver: empty)
        }
    }
}
