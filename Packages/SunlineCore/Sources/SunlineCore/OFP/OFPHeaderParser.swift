import Foundation

/// Parses the OFP header identity, the three disagreeing time bases, and the
/// verbatim free-text regions (Route Summary, ATC Items 7–16) from the
/// whitelisted positioned text.
///
/// The three time bases genuinely disagree and the OFP carries all three; none
/// is chosen over the others:
/// - **scheduled** — `01.45z` / `09.30z` (block `07.45`), the STD/STA clocks;
/// - **estimated** — the parenthesised `02.50z` / `09.58z` (block `07.08`);
/// - **ATC plan** — EOBT `0225` (from `-KEWR0225`) and total EET `0717`
///   (from `-LSZH0717`).
///
/// The redundant `07.08` is *not* stored as a base — it is derived
/// (taxi + trip + taxi) and used only by the self-consistency check.
public enum OFPHeaderParser {

    public struct Parsed: Sendable, Equatable {
        public var header: OFPRawHeader
        public var routeSummary: [String]
        public var atcFlightPlan: [String]
    }

    public static func parse(_ document: PositionedDocument) -> Parsed {
        var header = OFPRawHeader()

        // Running page header → flight number, date, OFP release.
        if let pageHeader = document.pages.first?.lines
            .first(where: { OFPTableLocator.isPageHeader($0) })?.cells.first?.text
        {
            let tokens = pageHeader.split(separator: " ").map(String.init)
            header.flightNumber = tokens.first
            if let dated = tokens.first(where: {
                $0.hasSuffix("Z") && $0.contains(where: \.isLetter)
            }) {
                header.dateRaw = String(dated.dropLast())  // 18Aug26Z -> 18Aug26
            }
            if let release = firstMatch(pageHeader, #"RLS .*Z"#)?.first {
                header.ofpRelease = release
            }
        }

        // Page-1 identity strip cells.
        let stripCells = (document.pages.first?.lines ?? [])
            .filter { !OFPTableLocator.isPageHeader($0) }
            .flatMap(\.cells)
            .map(\.text)
        for text in stripCells {
            if header.callsignAtc == nil,
                text.range(of: #"^[A-Z]{2,3}[0-9]+[A-Z]?$"#, options: .regularExpression) != nil
            {
                header.callsignAtc = text
            }
            if header.aircraftType == nil,
                text.range(of: #"^[A-Z][0-9]{3}$"#, options: .regularExpression) != nil
            {
                header.aircraftType = text
            }
            if header.taxiOutRaw == nil, let m = firstMatch(text, #"^Taxi out\s+(\S+)"#) {
                header.taxiOutRaw = m[1]
            }
            if header.taxiInRaw == nil, let m = firstMatch(text, #"^Taxi in\s+(\S+)"#) {
                header.taxiInRaw = m[1]
            }
            // ICAO/IATA pair with its scheduled + estimated clocks.
            if let m = firstMatch(text, #"^([A-Z]{4})/[A-Z]{3}\s+(\S+)\s+\((\S+)\)"#) {
                let icao = m[1]
                if header.departureIcao == nil {
                    header.departureIcao = icao
                    header.scheduledBlock = mergingOff(header.scheduledBlock, m[2])
                    header.estimatedBlock = mergingOff(header.estimatedBlock, m[3])
                } else if header.arrivalIcao == nil {
                    header.arrivalIcao = icao
                    header.scheduledBlock = mergingOn(header.scheduledBlock, m[2])
                    header.estimatedBlock = mergingOn(header.estimatedBlock, m[3])
                }
            }
            // Block figure: "07.45 (07.08)".
            if let m = firstMatch(text, #"^([0-9]{2}\.[0-9]{2})\s+\(([0-9]{2}\.[0-9]{2})\)"#) {
                header.scheduledBlock = mergingBlock(header.scheduledBlock, m[1])
                header.estimatedBlock = mergingBlock(header.estimatedBlock, m[2])
            }
            // Departure airport box (page 1): "N4041.5 W07410.1" and "18ft".
            // The printed form spaces lat and lon apart; the shared coordinate
            // parser wants them adjacent, so strip whitespace before parsing.
            if header.departureRawCoordinates == nil,
                text.range(
                    of: #"^[NS]\d{4}\.\d\s+[EW]\d{5}\.\d$"#, options: .regularExpression) != nil,
                let coordinate = OFPFieldScalars.coordinate(
                    text.replacingOccurrences(of: " ", with: ""))
            {
                header.departureRawCoordinates = text
                header.departureLatitude = coordinate.latitude
                header.departureLongitude = coordinate.longitude
            }
            if header.departureFieldElevationFt == nil, let m = firstMatch(text, #"^(\d{1,5})ft$"#)
            {
                header.departureFieldElevationFt = Int(m[1])
            }
        }

        // Free-text regions and the ATC time base.
        var routeSummary: [String] = []
        var atc: [String] = []
        var region = ""
        for page in document.pages {
            for line in page.lines {
                let head = line.cells.first?.text ?? ""
                switch head {
                case "Route Summary":
                    region = "route"
                    continue
                case "ATC Flight Plan":
                    region = "atc"
                    continue
                case "Main Route":
                    region = ""
                    continue
                default: break
                }
                switch region {
                case "route": routeSummary.append(line.text)
                case "atc":
                    atc.append(line.text)
                    if let m = firstMatch(head, #"^-KEWR(\d{4})$"#) {
                        header.atcPlan = OFPTimeBase(
                            off: m[1], on: header.atcPlan?.on, block: header.atcPlan?.block)
                    }
                    if let m = firstMatch(head, #"^-LSZH(\d{4})$"#) {
                        header.atcPlan = OFPTimeBase(
                            off: header.atcPlan?.off ?? "", on: nil, block: m[1])
                    }
                default: break
                }
            }
        }

        return Parsed(header: header, routeSummary: routeSummary, atcFlightPlan: atc)
    }

    // MARK: - Helpers

    private static func mergingOff(_ base: OFPTimeBase?, _ off: String) -> OFPTimeBase {
        OFPTimeBase(off: off, on: base?.on, block: base?.block)
    }
    private static func mergingOn(_ base: OFPTimeBase?, _ on: String) -> OFPTimeBase {
        OFPTimeBase(off: base?.off ?? "", on: on, block: base?.block)
    }
    private static func mergingBlock(_ base: OFPTimeBase?, _ block: String) -> OFPTimeBase {
        OFPTimeBase(off: base?.off ?? "", on: base?.on, block: block)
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
