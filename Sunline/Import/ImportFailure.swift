import Foundation
import SunlineCore

/// A staged, copyable import failure.
///
/// Every OFP other than the LX19 reference is unknown territory, and when one fails
/// the parser usually has to be fixed from a screenshot, without the document in hand.
/// So a failure names the **stage** it died in, the **specific error**, and enough
/// **context** to act on — the row that failed, the designator that would not decode,
/// the ICAO that was not found. "Import failed" alone is useless.
struct ImportFailure: Error, Identifiable {

    /// The pipeline stage that failed, in the order the spec names them. ``transfer`` is
    /// the odd one out — not an OFP-pipeline stage but a flight *import* that could not be
    /// read (a saved flight from another device, e.g. one written by a newer app) — kept
    /// here so a transfer failure reuses the same staged, copyable error screen.
    enum Stage: String {
        case extraction = "Extraction"
        case tableLocation = "Table location"
        case rowParsing = "Row parsing"
        case reconciliation = "Reconciliation"
        case planConstruction = "Plan construction"
        case transfer = "Transfer"
    }

    let id = UUID()
    let stage: Stage
    /// The specific error in the most human form the underlying type offers.
    let detail: String
    /// Extra locating context: the source filename, and the row / designator / ICAO
    /// at fault where the error carries one.
    let context: String?

    init(stage: Stage, error: Error, context: String? = nil) {
        self.stage = stage
        self.detail = Self.describe(error)
        self.context = context
    }

    init(stage: Stage, detail: String, context: String? = nil) {
        self.stage = stage
        self.detail = detail
        self.context = context
    }

    /// A multi-line, copyable report — the exact thing to paste into a bug note.
    var report: String {
        var lines = ["Sunline import failed.", "Stage: \(stage.rawValue)", "Error: \(detail)"]
        if let context { lines.append("Context: \(context)") }
        return lines.joined(separator: "\n")
    }

    /// The most informative string a given error type can give. Domain errors carry
    /// their own specifics; anything else falls back to its debug description.
    private static func describe(_ error: Error) -> String {
        switch error {
        case let error as FlightPlanError: return error.message
        case let error as CustomStringConvertible: return error.description
        default: return String(describing: error)
        }
    }
}
