import Foundation

/// A geometry-faithful transcription of a PDF: pages of lines, each line a row
/// of cells with horizontal extents. This is the **seam** between the
/// Apple-only extraction layer (`SunlineImport`, which fills it from PDFKit) and
/// the pure parsing layer (this package, which reads it). It carries *geometry
/// only* — no table semantics. Which x-band is which OFP column, and how three
/// physical lines stack into one waypoint row, is the parser's job, not the
/// extractor's; that is what keeps PDFKit out of the domain.
///
/// Coordinates are in **PDF points with a top-left origin** (y grows downward,
/// as a reader scans), already flipped from PDFKit's bottom-left page space so
/// the serialized fixture reads top-to-bottom. Values are rounded (see
/// ``PositionedText/coordinatePrecision``) so the committed fixture is stable
/// and diffable across runs.
public struct PositionedDocument: Sendable, Codable, Equatable {
    public var pages: [PositionedPage]

    public init(pages: [PositionedPage]) {
        self.pages = pages
    }
}

/// One page of positioned lines, ordered top-to-bottom.
public struct PositionedPage: Sendable, Codable, Equatable {
    /// 1-based page number in the source document.
    public var pageNumber: Int
    /// Page height in points, retained so a consumer can reason in either origin.
    public var height: Double
    /// Lines in reading order (top-to-bottom).
    public var lines: [PositionedLine]

    public init(pageNumber: Int, height: Double, lines: [PositionedLine]) {
        self.pageNumber = pageNumber
        self.height = height
        self.lines = lines
    }
}

/// One horizontal line of text: cells sharing a baseline, ordered left-to-right.
public struct PositionedLine: Sendable, Codable, Equatable {
    /// Distance of the line from the top of the page, in points (rounded).
    public var y: Double
    /// Cells on this line, ordered by increasing `xMin`.
    public var cells: [PositionedCell]

    public init(y: Double, cells: [PositionedCell]) {
        self.y = y
        self.cells = cells
    }

    /// The line's cell texts joined by single spaces — a convenience for
    /// free-text regions (Route Summary, ATC block) and for `contains`-style
    /// scans. Column association is via ``cells``, not this.
    public var text: String {
        cells.map(\.text).joined(separator: " ")
    }
}

/// One run of text with a horizontal extent. A cell is a maximal group of
/// glyphs on a line not separated by a column-sized gap; a single interior
/// space (e.g. `FUEL CHECK`) stays within one cell.
public struct PositionedCell: Sendable, Codable, Equatable {
    /// Left edge in points (rounded).
    public var xMin: Double
    /// Right edge in points (rounded).
    public var xMax: Double
    /// The cell's text, interior single spaces preserved.
    public var text: String

    public init(xMin: Double, xMax: Double, text: String) {
        self.xMin = xMin
        self.xMax = xMax
        self.text = text
    }

    /// Horizontal midpoint — the stable anchor for assigning a cell to a
    /// column band.
    public var xMid: Double { (xMin + xMax) / 2 }
}

public enum PositionedText {
    /// Rounding applied to all point coordinates before serialization, in
    /// points. One decimal place keeps the committed fixture stable against
    /// sub-point float jitter while preserving column ordering.
    public static let coordinatePrecision: Double = 10  // 1 / 0.1 pt

    /// Round a point coordinate to ``coordinatePrecision``.
    public static func round(_ value: Double) -> Double {
        (value * coordinatePrecision).rounded() / coordinatePrecision
    }
}
