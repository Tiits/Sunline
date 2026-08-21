import Foundation

/// Builds the committed text fixture from extracted positioned text by a
/// **whitelist** — keeping named regions and cells, never removing them.
///
/// This direction matters. A blacklist ("strip the phone number, the
/// registration…") fails silently the first time an OFP carries a sensitive
/// field we did not anticipate. A whitelist drops anything it was not told to
/// keep, so a new field is excluded by default. If Part 2 later needs one more
/// piece (a DOF from ATC Item 18, say), add *that subfield by name* here — never
/// relax this into a blacklist.
///
/// What is kept, and why each is safe to commit:
/// - **Route Summary**, verbatim — waypoint/airway identifiers; Part 2 decodes
///   the oceanic designators from it.
/// - **ATC Flight Plan, ICAO Items 7–16 only** — up to and including the
///   `-LSZH0717` line. Item 18 (the `-PBN/…` trailer) is dropped wholesale; it
///   is where registration, SELCAL, Mode S code and the ops phone all live.
/// - **Header identity** — flight number, origin/destination ICAO, aircraft
///   type, date and the three time bases. Aircraft registration is dropped.
/// - **Main Route table** — only the columns we parse (through TTM). The fuel
///   columns (CBURN/BURN, REQ FOB, EF TOT) are dropped: unparsed and
///   commercially sensitive.
///
/// A canary test (always-run) guards the output against known sensitive tokens;
/// the redactor is the mechanism, the canary is the proof.
public enum OFPFixtureRedaction {

    /// Produce the redacted positioned document to be committed as the fixture.
    public static func redactedForFixture(_ document: PositionedDocument) -> PositionedDocument {
        // Pre-locate the Main Route to know its page span and fuel-column edge.
        let mainRoute = try? OFPTableLocator.locateMainRoute(in: document)
        let fuelEdge = mainRoute?.bands.fuel ?? 408

        var region: Region = .none
        var atcComplete = false
        var mainRouteStarted = false
        var mainRouteEnded = false

        var outPages: [PositionedPage] = []
        for page in document.pages {
            // Reset per-page region for the header pages; the Main Route region
            // persists across pages until the ARR line closes it.
            if page.pageNumber == 1 {
                region = .strip
            } else if !mainRouteStarted {
                region = .none
            }

            var kept: [PositionedLine] = []
            for line in page.lines {
                let head = line.cells.first?.text ?? ""

                if OFPTableLocator.isPageHeader(line) {
                    if page.pageNumber <= mainRoutePageCeiling { kept.append(line) }
                    continue
                }
                if OFPTableLocator.isClassificationFooter(line) {
                    if mainRouteStarted && !mainRouteEnded { kept.append(line) }
                    continue
                }

                // Departure airport box (page 1, outside the identity strip):
                // keep the position and field-elevation cells, drop the rest of
                // the box (planned FL, ATIS labels).
                if page.pageNumber == 1, let departure = keepingDepartureBoxCells(line) {
                    kept.append(departure)
                    continue
                }

                switch head {
                case "Remarks":
                    region = .none
                    continue
                case "Route Summary":
                    region = .routeSummary
                    kept.append(line)
                    continue
                case "ATC Flight Plan":
                    region = .atc
                    atcComplete = false
                    kept.append(line)
                    continue
                case "Main Route":
                    region = .mainRoute
                    mainRouteStarted = true
                    kept.append(line)
                    continue
                default:
                    break
                }

                switch region {
                case .strip:
                    if let filtered = keepingStripCells(line) { kept.append(filtered) }
                case .routeSummary:
                    kept.append(line)
                case .atc:
                    if atcComplete { continue }
                    kept.append(line)
                    if head.hasPrefix("-LSZH") { atcComplete = true }  // last of Items 7–16
                case .mainRoute:
                    if OFPTableLocator.isArrLine(line) {
                        kept.append(line)  // keep the bracket marker
                        region = .none
                        mainRouteEnded = true
                        continue
                    }
                    if let filtered = droppingFuelCells(line, fuelEdge: fuelEdge) {
                        kept.append(filtered)
                    }
                case .none:
                    continue
                }
            }
            if !kept.isEmpty {
                outPages.append(
                    PositionedPage(pageNumber: page.pageNumber, height: page.height, lines: kept)
                )
            }
        }
        return PositionedDocument(pages: outPages)
    }

    // MARK: - Region model

    private enum Region { case none, strip, routeSummary, atc, mainRoute }

    /// Pages that may carry the running header in the committed fixture (the
    /// header + Main Route span pages 1–5; the fuel/ETOPS detail pages are out).
    private static let mainRoutePageCeiling = 5

    // MARK: - Cell filters

    /// The page-1 identity strip: keep only cells whose shape is a whitelisted
    /// header field. The aircraft registration matches none of these and is
    /// dropped. Returns `nil` if nothing survives.
    private static func keepingStripCells(_ line: PositionedLine) -> PositionedLine? {
        let cells = line.cells.filter { isWhitelistedStripCell($0.text) }
        return cells.isEmpty ? nil : PositionedLine(y: line.y, cells: cells)
    }

    /// The page-1 departure airport box: keep only the position (`N4041.5
    /// W07410.1`) and field-elevation (`18ft`) cells. Returns `nil` if neither
    /// is on the line.
    private static func keepingDepartureBoxCells(_ line: PositionedLine) -> PositionedLine? {
        let cells = line.cells.filter { isDepartureBoxCell($0.text) }
        return cells.isEmpty ? nil : PositionedLine(y: line.y, cells: cells)
    }

    private static func isDepartureBoxCell(_ text: String) -> Bool {
        text.range(of: #"^[NS]\d{4}\.\d\s+[EW]\d{5}\.\d$"#, options: .regularExpression) != nil
            || text.range(of: #"^\d{1,5}ft$"#, options: .regularExpression) != nil
    }

    private static func isWhitelistedStripCell(_ text: String) -> Bool {
        // ATC callsign (SWR19C), aircraft type (A333), an ICAO/IATA pair with
        // its times (KEWR/EWR 01.45z (02.50z)), a block-time figure
        // (07.45 (07.08)), or a taxi figure. Registration (HB-JHB) matches none.
        let patterns = [
            #"^[A-Z]{2,3}[0-9]+[A-Z]?$"#,  // callsign
            #"^[A-Z][0-9]{3}$"#,  // aircraft type
            #"^[A-Z]{4}/[A-Z]{3}\b"#,  // ICAO/IATA + times
            #"^[0-9]{2}\.[0-9]{2}\b"#,  // block time
            #"^Taxi\b"#,  // taxi figures
        ]
        return patterns.contains { text.range(of: $0, options: .regularExpression) != nil }
    }

    /// A Main Route line with the fuel columns removed. Returns `nil` if nothing
    /// survives (a pure `ETO`/`SC` dots continuation line).
    private static func droppingFuelCells(_ line: PositionedLine, fuelEdge: Double)
        -> PositionedLine?
    {
        let cells = line.cells.filter { $0.xMin < fuelEdge - 4 }
        return cells.isEmpty ? nil : PositionedLine(y: line.y, cells: cells)
    }
}
