import Foundation
import Testing

@testable import SunlineCore

/// Parsing tests for the OFP text-extraction (Part 1). These run **always** —
/// off the committed, redacted positioned-text fixture — so CI exercises the
/// parser with no PDF present. The PDF-dependent extraction test lives in
/// `SunlineImport` and skips cleanly when the OFP is absent.
///
/// The acceptance oracle is the hand transcription (`lx19_ofp_raw_rows.json`).
/// The parser is faithful to the *Main Route table only*; where the hand
/// transcription pre-applied a Part-2 step (sourcing KEWR's coordinate from the
/// page-1 airport box; writing `GND` on the blank-FL ground rows) the parser and
/// oracle legitimately differ. Those differences are **enumerated** below, not
/// papered over: any *unexpected* difference fails the suite.
@Suite("OFP parsing")
struct OFPParsingTests {

    // MARK: - Fixtures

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

    private static let parsed: OFPRawDocument = {
        // swift-format-ignore
        return try! OFPParser.parse(positioned)
    }()

    private struct Oracle: Decodable { let waypoints: [OFPRawWaypointRow] }
    private static let oracle: [OFPRawWaypointRow] = {
        let url = fixtureURL("lx19_ofp_raw_rows", "json")
        // swift-format-ignore
        return try! JSONDecoder().decode(Oracle.self, from: try! Data(contentsOf: url)).waypoints
    }()

    // MARK: - Shape

    @Test("Parses all 39 Main Route rows in order")
    func rowCount() {
        #expect(Self.parsed.waypoints.count == 39)
        #expect(Self.parsed.waypoints.map(\.seq) == Array(1...39))
        #expect(Self.parsed.waypoints.first?.ident == "KEWR")
        #expect(Self.parsed.waypoints.last?.ident == "LSZH")
    }

    @Test("The three contingency-table fixes never leak into the Main Route")
    func contingencyExcluded() {
        // XIDIL / BIBAX / RBT / RAMBOUILLET belong to the DP SIRIC and DEST-2
        // ALTN tables, which sit after the ARR: bracket and must be excluded.
        let idents = Set(Self.parsed.waypoints.map(\.ident))
        for stray in ["XIDIL", "BIBAX", "RBT", "RAMBOUILLET", "LFPG", "LFPO"] {
            #expect(!idents.contains(stray), "contingency fix \(stray) leaked in")
        }
    }

    // MARK: - Field-for-field acceptance vs the hand transcription

    /// The only differences the parser is *allowed* to have from the oracle —
    /// each correct Part-1 behaviour the hand transcription records differently.
    /// Keyed `"seq.field"`. The suite fails if this set changes, so a new
    /// difference cannot slip in silently.
    ///
    /// (seq 1's coordinate now lives in the header, not this row — the oracle's
    /// row is null and the parser's is null, so they agree; and the source_page
    /// transcription error is fixed — so those are no longer differences.)
    private static let expectedDifferences: Set<String> = [
        // seq 1 / 2 / 39: the FL column is blank on the ground/taxi rows; the
        // oracle wrote GND, Part 1 does not reclassify (that is Part 2). seq 1
        // also carries a convention elapsed 0 against its null TTM.
        "1.flightLevel", "1.elapsedMinutes", "2.flightLevel", "39.flightLevel",
    ]

    @Test("Every field matches the hand transcription except the enumerated Part-2 differences")
    func acceptanceMatchesOracle() {
        #expect(Self.parsed.waypoints.count == Self.oracle.count)
        var actual: Set<String> = []
        for (p, o) in zip(Self.parsed.waypoints, Self.oracle) {
            #expect(p.seq == o.seq)
            for field in fieldDifferences(parser: p, oracle: o) {
                actual.insert("\(o.seq).\(field)")
            }
        }
        // No unexpected differences, and every enumerated difference is real.
        #expect(
            actual == Self.expectedDifferences,
            "diff set changed: \(actual.symmetricDifference(Self.expectedDifferences))")
    }

    /// Compare the fields both sides carry. `inboundTrackDeg` is compared only
    /// where the oracle records a value (verified true tracks on the airborne
    /// rows; null on the stub rows) — so it is now asserted for all 36 airborne
    /// rows and skipped on the three stub rows.
    private func fieldDifferences(parser p: OFPRawWaypointRow, oracle o: OFPRawWaypointRow)
        -> [String]
    {
        var diffs: [String] = []
        func c(_ name: String, _ a: AnyHashable?, _ b: AnyHashable?) {
            if a != b { diffs.append(name) }
        }
        c("ident", p.ident, o.ident)
        c("airwayRaw", p.airwayRaw, o.airwayRaw)
        c("fullnameRaw", p.fullnameRaw, o.fullnameRaw)
        c("firRaw", p.firRaw, o.firRaw)
        c("legDistanceNm", p.legDistanceNm, o.legDistanceNm)
        c("flightLevel", p.flightLevel, o.flightLevel)
        c("ttmRaw", p.ttmRaw, o.ttmRaw)
        c("elapsedMinutes", p.elapsedMinutes, o.elapsedMinutes)
        c("latitude", p.latitude, o.latitude)
        c("longitude", p.longitude, o.longitude)
        c("rawCoordinates", p.rawCoordinates, o.rawCoordinates)
        c("sourcePage", p.sourcePage, o.sourcePage)
        if o.inboundTrackDeg != nil { c("inboundTrackDeg", p.inboundTrackDeg, o.inboundTrackDeg) }
        return diffs
    }

    // MARK: - Traps

    @Test("TTM is H.MM, not decimal hours; the block-time identity holds")
    func blockTimeIdentity() {
        // 6.45 is 6 h 45 m = 405 min, not 6.75 h.
        #expect(OFPFieldScalars.ttmMinutes("6.45") == 405)
        #expect(OFPFieldScalars.ttmMinutes("0.19") == 19)
        #expect(OFPFieldScalars.ttmMinutes("7.08") == 428)
        // The document's own arithmetic: taxi .19 + trip 6.45 + taxi .04 = 7.08.
        let identity = OFPParser.blockTimeIdentity(Self.parsed)
        #expect(identity != nil)
        #expect(identity?.taxiOutMinutes == 19)
        #expect(identity?.tripMinutes == 405)
        #expect(identity?.taxiInMinutes == 4)
        #expect(identity?.blockMinutes == 428)
        #expect(identity?.holds == true)
    }

    @Test("Coordinates are degrees + decimal minutes; the departure point is KEWR's reference")
    func coordinateRoundTrip() {
        // N4041.5W07410.1 = 40°41.5′N 074°10.1′W = KEWR reference (40.6917, -74.1683).
        let kewr = OFPFieldScalars.coordinate("N4041.5W07410.1")
        #expect(kewr == OFPFieldScalars.Coordinate(latitude: 40.6917, longitude: -74.1683))
        // A Main Route fix the parser actually resolves: first TOC.
        let toc = OFPFieldScalars.coordinate("N4221.4W07019.4")
        #expect(toc == OFPFieldScalars.Coordinate(latitude: 42.3567, longitude: -70.3233))
        // A plain fix name is not a coordinate.
        #expect(OFPFieldScalars.coordinate("HARTFORD") == nil)
    }

    @Test("The FL column is a state, not a missing number")
    func flightLevelStates() {
        #expect(OFPFieldScalars.flightLevel("CLB") == "CLB")
        #expect(OFPFieldScalars.flightLevel("DSC") == "DSC")
        #expect(OFPFieldScalars.flightLevel("370") == "FL370")
        #expect(OFPFieldScalars.flightLevel("") == nil)
        // In the parsed route: BRADD is FL370, LSZH14 is DSC (not reclassified).
        let byIdent = Dictionary(
            Self.parsed.waypoints.map { ($0.ident, $0) }, uniquingKeysWith: { a, _ in a })
        #expect(byIdent["BRADD"]?.flightLevel == "FL370")
        #expect(byIdent["LSZH14"]?.flightLevel == "DSC")
    }

    @Test("MT (TT): the parenthesised value is captured as the true inbound track")
    func trueTrackCaptured() {
        #expect(OFPFieldScalars.magneticAndTrueTrack("062(049)")?.true == 49)
        #expect(OFPFieldScalars.magneticAndTrueTrack("062(049)")?.magnetic == 62)
        // Every airborne row (with a printed MT (TT)) carries a true track in
        // range; the ground/taxi stub rows carry none.
        for row in Self.parsed.waypoints {
            if let track = row.inboundTrackDeg {
                #expect((0..<360).contains(track), "\(row.ident) track \(track) out of range")
            }
        }
        let byIdent = Dictionary(
            Self.parsed.waypoints.map { ($0.ident, $0) }, uniquingKeysWith: { a, _ in a })
        #expect(byIdent["MERIT"]?.inboundTrackDeg == 49)
        #expect(byIdent["KEWR"]?.inboundTrackDeg == nil)  // stub row, no MT (TT)
    }

    @Test("Named fixes with no printed coordinate stay null (no invention)")
    func namedFixesStayNull() {
        let byIdent = Dictionary(
            Self.parsed.waypoints.map { ($0.ident, $0) }, uniquingKeysWith: { a, _ in a })
        // Oceanic designators are NOT decoded in Part 1.
        for oceanic in ["H4750", "4940N", "5130N", "H5220"] {
            #expect(byIdent[oceanic]?.latitude == nil, "\(oceanic) should be unresolved in Part 1")
            #expect(byIdent[oceanic]?.rawCoordinates == nil)
        }
        // Named enroute fixes have no coordinate anywhere in the document.
        #expect(byIdent["MERIT"]?.latitude == nil)
        #expect(byIdent["SIRIC"]?.latitude == nil)
    }

    // MARK: - Header

    @Test("Header identity is recovered from the whitelisted regions")
    func headerIdentity() {
        let h = Self.parsed.header
        #expect(h.flightNumber == "LX19")
        #expect(h.callsignAtc == "SWR19C")
        #expect(h.aircraftType == "A333")
        #expect(h.departureIcao == "KEWR")
        #expect(h.arrivalIcao == "LSZH")
        #expect(h.dateRaw == "18Aug26")
        #expect(h.ofpRelease == "RLS 6 / 18Aug26 01.33Z")
    }

    @Test("Departure position and field elevation are header fields; the runway row stays null")
    func departurePositionInHeader() {
        // Printed on page 1 (the airport box): N4041.5 W07410.1 / 18ft. This is
        // a header field — Part 2 reads the terminal from here rather than from
        // the Main Route table, which genuinely prints no coordinate for it.
        let h = Self.parsed.header
        #expect(h.departureRawCoordinates == "N4041.5 W07410.1")
        #expect(h.departureLatitude == 40.6917)
        #expect(h.departureLongitude == -74.1683)
        #expect(h.departureFieldElevationFt == 18)
        // The runway/stub rows remain faithfully null — the row data is honest.
        let kewr = Self.parsed.waypoints[0]
        #expect(kewr.ident == "KEWR")
        #expect(kewr.latitude == nil)
        #expect(kewr.longitude == nil)
        #expect(kewr.rawCoordinates == nil)
    }

    @Test("All three disagreeing time bases are captured, none chosen over the others")
    func threeTimeBases() {
        let h = Self.parsed.header
        #expect(h.scheduledBlock == OFPTimeBase(off: "01.45z", on: "09.30z", block: "07.45"))
        #expect(h.estimatedBlock == OFPTimeBase(off: "02.50z", on: "09.58z", block: "07.08"))
        #expect(h.atcPlan == OFPTimeBase(off: "0225", on: nil, block: "0717"))
    }

    @Test("The Route Summary and ATC Items 7–16 are captured verbatim")
    func verbatimRegions() {
        #expect(Self.parsed.routeSummary.first?.hasPrefix("KEWRR22R EWR5 MERIT") == true)
        #expect(Self.parsed.routeSummary.count == 4)
        #expect(Self.parsed.atcFlightPlan.first == "(FPL-SWR19C-IS")
        #expect(Self.parsed.atcFlightPlan.last == "-LSZH0717")  // last of Items 7–16
        // Item 18 (the -PBN/… trailer with REG/SEL/CODE/TEL) is excluded.
        #expect(!Self.parsed.atcFlightPlan.contains { $0.contains("PBN") })
    }

    // MARK: - Privacy canary (always runs)

    @Test("The committed positioned-text fixture leaks no sensitive token")
    func fixtureCanary() throws {
        let url = Self.fixtureURL("lx19_ofp.postext", "json")
        let text = try String(contentsOf: url, encoding: .utf8)
        // Match patterns, never literal secrets — do not put a phone number in a
        // test file to check it is absent.
        for token in ["TEL", "REG/", "SEL/", "CODE/", "RMK/", "PBN/"] {
            #expect(!text.contains(token), "sensitive token \(token) present in fixture")
        }
        #expect(
            text.range(of: #"HB-[A-Z]{3}"#, options: .regularExpression) == nil,
            "registration present")
        #expect(
            text.range(of: #"[0-9]{9,}"#, options: .regularExpression) == nil,
            "long digit run present")
    }
}
