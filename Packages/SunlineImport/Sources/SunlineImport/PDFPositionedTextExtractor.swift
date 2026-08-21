import CoreGraphics
import Foundation
import PDFKit
import SunlineCore

/// Turns a PDF into a ``PositionedDocument`` using PDFKit's selection geometry.
///
/// ## Why selection, not `characterBounds(at:)`
///
/// The obvious primitive, `characterBounds(at:)` per character index, is
/// **unreliable on this document**. The reference OFP is produced by Sabre's
/// "XF Rendering Server", which lays each table cell out as its own text object
/// in a content-stream order that is not reading order. On such PDFs PDFKit's
/// `characterBounds(at:)` returns positions that disagree with the rendered
/// page — e.g. it scatters the letters of `POSITION` across three different
/// baselines — so glyph-by-glyph reconstruction produces scrambled rows.
///
/// `selection(for: CGRect)` and `PDFSelection.selectionsByLine()`, by contrast,
/// go through PDFKit's own layout engine (the one that renders), and return the
/// **true** geometry: each `selectionsByLine()` entry is a contiguous text run
/// (a table cell, or a whole free-text line) with a correct bounding box and
/// string. We take the whole page as one selection, split it into line runs,
/// and regroup the runs into visual lines by their vertical centre — because
/// the returned order follows the content stream, not the page.
///
/// This layer stays table-agnostic: it emits *where the text is*. Which x-band
/// is which OFP column, and how three physical lines stack into one waypoint
/// row, is the pure parser's job in `SunlineCore`.
///
/// ## Layout-engine dependence — re-verify on iOS
///
/// This depends on PDFKit's **layout engine** (selection geometry), not on
/// stored per-glyph metrics. That engine is a *separate implementation* on iOS
/// and macOS, so identical output is not guaranteed across platforms the way it
/// would be for `characterBounds`. It has been checked to reproduce the
/// committed fixture byte-for-byte on the iOS 18.5 Simulator (see
/// `tools/verify_ios_extraction.sh`). Re-verify that parity whenever PDFKit
/// changes (new OS/Xcode) or a differently rendered OFP appears — a silent
/// divergence here would break import on the target platform with nothing in
/// the macOS `swift test` suite to catch it.
public enum PDFPositionedTextExtractor {

    /// Tuning for regrouping line runs into visual lines.
    public struct Tuning: Sendable {
        /// Runs whose vertical centres fall within this many points share a
        /// line. Measured against the LX19 OFP: stacked sub-fields sit ~9.6 pt
        /// apart, so 3.5 pt separates them cleanly while tolerating the small
        /// centre drift between cells of differing glyph heights.
        public var lineTolerance: Double = 3.5

        public init() {}
    }

    public enum ExtractionError: Error, CustomStringConvertible {
        case cannotOpen(URL)
        case emptyDocument

        public var description: String {
            switch self {
            case .cannotOpen(let url): return "Cannot open PDF at \(url.path)"
            case .emptyDocument: return "PDF has no pages"
            }
        }
    }

    /// Extract positioned text from a PDF on disk.
    public static func extract(
        pdfAt url: URL,
        tuning: Tuning = Tuning()
    ) throws -> PositionedDocument {
        guard let document = PDFDocument(url: url) else {
            throw ExtractionError.cannotOpen(url)
        }
        return try extract(document: document, tuning: tuning)
    }

    /// Extract positioned text from an already-open `PDFDocument`.
    public static func extract(
        document: PDFDocument,
        tuning: Tuning = Tuning()
    ) throws -> PositionedDocument {
        guard document.pageCount > 0 else { throw ExtractionError.emptyDocument }

        var pages: [PositionedPage] = []
        for index in 0..<document.pageCount {
            guard let page = document.page(at: index) else { continue }
            let mediaBox = page.bounds(for: .mediaBox)
            let height = Double(mediaBox.height)
            let lines = reconstructLines(from: page, mediaBox: mediaBox, tuning: tuning)
            pages.append(
                PositionedPage(
                    pageNumber: index + 1,
                    height: PositionedText.round(height),
                    lines: lines
                )
            )
        }
        return PositionedDocument(pages: pages)
    }

    // MARK: - Geometry reconstruction

    /// A contiguous text run in top-left page coordinates.
    private struct Run {
        var yCenter: Double
        var xMin: Double
        var xMax: Double
        var text: String
    }

    private static func reconstructLines(
        from page: PDFPage,
        mediaBox: CGRect,
        tuning: Tuning
    ) -> [PositionedLine] {
        guard let pageSelection = page.selection(for: mediaBox) else { return [] }
        let height = Double(mediaBox.height)

        var runs: [Run] = []
        for lineSelection in pageSelection.selectionsByLine() {
            let text = (lineSelection.string ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            let bounds = lineSelection.bounds(for: page)
            guard bounds.width > 0, bounds.height > 0 else { continue }
            // Flip PDFKit's bottom-left origin to top-left and anchor on the
            // run's vertical centre (stable across differing glyph heights).
            runs.append(
                Run(
                    yCenter: height - Double(bounds.midY),
                    xMin: Double(bounds.minX),
                    xMax: Double(bounds.maxX),
                    text: text
                )
            )
        }
        guard !runs.isEmpty else { return [] }

        // Group runs into visual lines by vertical centre, then order each
        // line's cells left-to-right.
        runs.sort { $0.yCenter < $1.yCenter }
        var lines: [PositionedLine] = []
        var current: [Run] = []
        var anchorY = runs[0].yCenter
        for run in runs {
            if run.yCenter - anchorY > tuning.lineTolerance {
                lines.append(makeLine(from: current))
                current = []
                anchorY = run.yCenter
            }
            current.append(run)
        }
        if !current.isEmpty { lines.append(makeLine(from: current)) }
        return lines
    }

    private static func makeLine(from runs: [Run]) -> PositionedLine {
        let ordered = runs.sorted { $0.xMin < $1.xMin }
        let y = ordered.map(\.yCenter).min() ?? 0
        let cells = ordered.map {
            PositionedCell(
                xMin: PositionedText.round($0.xMin),
                xMax: PositionedText.round($0.xMax),
                text: $0.text
            )
        }
        return PositionedLine(y: PositionedText.round(y), cells: cells)
    }
}
