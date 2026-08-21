import Foundation

/// The Main Route column layout, derived from the table's own header row.
///
/// Column x-origins differ between tables in this document (the contingency
/// tables sit a few points to the right), so bands are **always** derived from
/// the header of the table being read — never hard-coded — and the contingency
/// tables are excluded anyway.
public struct OFPColumnBands: Sendable, Equatable {
    /// Left x-origin of the AWY/MOCA/MGA column.
    public var awy: Double
    /// Left x-origin of the MT (TT)/DIST/FL column.
    public var mt: Double
    /// Left x-origin of the IAS/·/MACH column.
    public var ias: Double
    /// Left x-origin of the WIND/T-D180/SHR column.
    public var wind: Double
    /// Left x-origin of the POSITION/FULLNAME/FIR column.
    public var position: Double
    /// Left x-origin of the TTM/ETO/SC column.
    public var ttm: Double
    /// Left x-origin of the first fuel column (CBURN) — the right edge of the
    /// data we parse; everything at or beyond it is dropped.
    public var fuel: Double

    /// The OFP columns we read (left to right, up to TTM).
    public enum Column: Sendable, Equatable {
        case awy, mt, ias, wind, position, ttm, fuel
    }

    /// Assign a cell (by its left edge) to a column band. A small negative slack
    /// tolerates a value that starts a hair left of its header label.
    public func column(forX x: Double) -> Column {
        let slack = 4.0
        if x >= fuel - slack { return .fuel }
        if x >= ttm - slack { return .ttm }
        if x >= position - slack { return .position }
        if x >= wind - slack { return .wind }
        if x >= ias - slack { return .ias }
        if x >= mt - slack { return .mt }
        return .awy
    }

    /// Derive bands from a Main Route column-header line (the one carrying
    /// `AWY`, `MT (TT)`, `POSITION`, `TTM`). Returns `nil` if the required
    /// labels are not all present.
    public static func derive(fromHeader line: PositionedLine) -> OFPColumnBands? {
        func x(where predicate: (String) -> Bool) -> Double? {
            line.cells.first(where: { predicate($0.text) })?.xMin
        }
        guard
            let awy = x(where: { $0.hasPrefix("AWY") }),
            let mt = x(where: { $0.hasPrefix("MT") }),
            let position = x(where: { $0.contains("POSITION") }),
            let ttm = x(where: { $0.hasPrefix("TTM") })
        else { return nil }
        // IAS / WIND may be absent from a given header variant; fall back to
        // sensible inter(mt, position) values so band edges stay ordered.
        let ias = x(where: { $0.hasPrefix("IAS") }) ?? (mt + (position - mt) * 0.4)
        let wind = x(where: { $0.hasPrefix("WIND") }) ?? (mt + (position - mt) * 0.7)
        let fuel = x(where: { $0.hasPrefix("CBURN") }) ?? (ttm + 40)
        return OFPColumnBands(
            awy: awy, mt: mt, ias: ias, wind: wind,
            position: position, ttm: ttm, fuel: fuel
        )
    }
}

/// Locates the single "Main Route" table in a positioned OFP and returns its
/// data lines, page furniture removed.
///
/// The document holds **three** route tables; only "Main Route" is the flight.
/// It is bracketed by a `DEP: RWY …` line and an `ARR: …` line and spans several
/// pages; the contingency tables (`DP SIRIC …`, `DEST 2 …`) come *after* the
/// `ARR:` line and are excluded by construction. Between the brackets we drop
/// repeated page headers, `Classification:` footers, the `Main Route` heading,
/// and the three column-header sub-lines — keeping only waypoint data lines.
public enum OFPTableLocator {

    /// A data line together with the 1-based page it came from.
    public struct DataLine: Sendable, Equatable {
        public var page: Int
        public var line: PositionedLine
    }

    public struct MainRoute: Sendable, Equatable {
        public var bands: OFPColumnBands
        public var lines: [DataLine]
    }

    public static func locateMainRoute(in document: PositionedDocument) throws -> MainRoute {
        // Flatten to (page, line) in reading order.
        var flat: [(page: Int, line: PositionedLine)] = []
        for page in document.pages {
            for line in page.lines { flat.append((page.pageNumber, line)) }
        }

        guard let depIndex = flat.firstIndex(where: { isDepLine($0.line) }) else {
            throw OFPParseError.mainRouteNotFound
        }
        guard let arrOffset = flat[(depIndex + 1)...].firstIndex(where: { isArrLine($0.line) })
        else {
            throw OFPParseError.mainRouteNotFound
        }

        var bands: OFPColumnBands?
        var dataLines: [DataLine] = []
        for entry in flat[(depIndex + 1)..<arrOffset] {
            let line = entry.line
            if isPageHeader(line) || isClassificationFooter(line) || isSectionHeading(line) {
                continue
            }
            if isColumnHeaderLine(line) {
                if bands == nil { bands = OFPColumnBands.derive(fromHeader: line) }
                continue
            }
            dataLines.append(DataLine(page: entry.page, line: line))
        }

        guard let bands else { throw OFPParseError.columnHeaderNotFound }
        return MainRoute(bands: bands, lines: dataLines)
    }

    // MARK: - Line classification

    private static func firstCellText(_ line: PositionedLine) -> String {
        line.cells.first?.text ?? ""
    }

    static func isDepLine(_ line: PositionedLine) -> Bool {
        firstCellText(line).hasPrefix("DEP:")
    }

    static func isArrLine(_ line: PositionedLine) -> Bool {
        firstCellText(line).hasPrefix("ARR:")
    }

    /// The repeated running header, e.g. `LX19 18Aug26Z EWR/ZRH RLS 6 / … 3/7`.
    static func isPageHeader(_ line: PositionedLine) -> Bool {
        guard line.cells.count == 1 else { return false }
        let text = line.cells[0].text
        return text.contains(" RLS ")
            && text.range(of: #"\d/\d$"#, options: .regularExpression) != nil
    }

    static func isClassificationFooter(_ line: PositionedLine) -> Bool {
        firstCellText(line).hasPrefix("Classification:")
    }

    /// A section heading such as `Main Route` (single left-column cell that is
    /// not a data row). `DEP:`/`ARR:` are handled separately as brackets.
    static func isSectionHeading(_ line: PositionedLine) -> Bool {
        firstCellText(line) == "Main Route"
    }

    /// One of the three column-header sub-lines, identified by its left cell.
    static func isColumnHeaderLine(_ line: PositionedLine) -> Bool {
        ["AWY", "MOCA", "MGA"].contains(firstCellText(line))
    }
}
