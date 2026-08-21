import Foundation

/// Assembles Main Route data lines into faithful ``OFPRawWaypointRow`` values.
///
/// Each logical waypoint spans up to three physical lines with stacked
/// sub-fields per column: AWY/MOCA/MGA, MT (TT)/DIST/FL, POSITION/FULLNAME/FIR,
/// TTM/·/· and so on. Rows are separated by a larger vertical gap than the lines
/// within a row; sub-line identity is taken from each line's distance below the
/// row top, so a fully blank middle line (dropped in redaction) does not shift
/// the mapping.
public enum OFPRowParser {

    /// Vertical gap (points) above which a new line begins a new waypoint row.
    /// Measured on the LX19 OFP: within-row sub-lines are ≤ ~12.5 pt apart,
    /// between-row gaps are ≥ ~17 pt.
    static let rowGap = 14.5
    /// Nominal spacing between a row's stacked sub-lines, used to map a line to
    /// sub-row 0/1/2 by its offset below the row top.
    static let subLineSpacing = 9.65

    public static func parseRows(_ mainRoute: OFPTableLocator.MainRoute) -> [OFPRawWaypointRow] {
        let bands = mainRoute.bands
        let rows = groupIntoRows(mainRoute.lines)
        return rows.enumerated().map { index, row in
            parseRow(row, seq: index + 1, bands: bands)
        }
    }

    // MARK: - Row grouping

    struct RawRow {
        var page: Int
        /// Physical sub-lines, index 0 = top (the ident/TTM line).
        var subLines: [(subRow: Int, line: PositionedLine)]
    }

    static func groupIntoRows(_ lines: [OFPTableLocator.DataLine]) -> [RawRow] {
        var rows: [RawRow] = []
        var current: [OFPTableLocator.DataLine] = []

        func flush() {
            guard let first = current.first else { return }
            let top = current.map(\.line.y).min() ?? first.line.y
            let subLines = current.map { entry -> (Int, PositionedLine) in
                let offset = entry.line.y - top
                let subRow = min(2, max(0, Int((offset / subLineSpacing).rounded())))
                return (subRow, entry.line)
            }
            rows.append(RawRow(page: first.page, subLines: subLines))
            current = []
        }

        var previous: OFPTableLocator.DataLine?
        for entry in lines {
            if let previous, entry.page != previous.page || entry.line.y - previous.line.y > rowGap
            {
                flush()
            }
            current.append(entry)
            previous = entry
        }
        flush()
        return rows
    }

    // MARK: - Row parsing

    private static func parseRow(
        _ row: RawRow,
        seq: Int,
        bands: OFPColumnBands
    ) -> OFPRawWaypointRow {
        // Bucket every cell by (column, subRow).
        var cells: [OFPColumnBands.Column: [Int: String]] = [:]
        for (subRow, line) in row.subLines {
            for cell in line.cells {
                let column = bands.column(forX: cell.xMin)
                // First cell wins for a given (column, subRow) slot.
                if cells[column, default: [:]][subRow] == nil {
                    cells[column, default: [:]][subRow] = cell.text
                }
            }
        }
        func value(_ column: OFPColumnBands.Column, _ subRow: Int) -> String? {
            cells[column]?[subRow]
        }

        let ttmRaw = value(.ttm, 0).flatMap(validTTM)
        let hasTTM = ttmRaw != nil

        // POSITION column: ident (0), fullname (1), fir (2).
        let positionIdent = value(.position, 0) ?? ""
        // Gate/taxi stub rows (no TTM) can absorb a stray fuel token into the
        // position cell; take the first whitespace token for those only.
        let ident =
            hasTTM
            ? positionIdent
            : positionIdent.split(separator: " ").first.map(String.init) ?? positionIdent

        let fullname = value(.position, 1)
        let coordinate = fullname.flatMap { OFPFieldScalars.coordinate($0) != nil ? $0 : nil }
        let parsed = coordinate.flatMap(OFPFieldScalars.coordinate)

        // MT column: MT (TT) track (0), DIST (1), FL (2).
        let trueTrack = value(.mt, 0).flatMap(OFPFieldScalars.magneticAndTrueTrack)?.true
        let distance = value(.mt, 1).flatMap { Int($0) }
        let flightLevel = value(.mt, 2).flatMap(OFPFieldScalars.flightLevel)

        return OFPRawWaypointRow(
            seq: seq,
            ident: ident,
            airwayRaw: value(.awy, 0),
            fullnameRaw: fullname,
            firRaw: value(.position, 2),
            legDistanceNm: distance,
            inboundTrackDeg: trueTrack,
            flightLevel: flightLevel,
            ttmRaw: ttmRaw,
            elapsedMinutes: ttmRaw.flatMap(OFPFieldScalars.ttmMinutes),
            latitude: parsed?.latitude,
            longitude: parsed?.longitude,
            rawCoordinates: coordinate,
            sourcePage: row.page
        )
    }

    /// Accept a TTM cell only if it is the `H.MM` value (guards against an
    /// `ETO`/`SC` placeholder such as `...` bleeding into the TTM band).
    private static func validTTM(_ text: String) -> String? {
        OFPFieldScalars.ttmMinutes(text) != nil ? text : nil
    }
}
