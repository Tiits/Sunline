import Foundation

/// What a picked import file is, decided by its **content** rather than its extension.
///
/// A flight transfer arrives through the very same document picker as an OFP and may be
/// named anything the sending device chose (AirDrop, Mail and Files all keep the sender's
/// name, and a user can rename freely). So the routing decision is made by sniffing the
/// bytes, never by trusting a suffix.
public enum FlightFileKind: Sendable, Equatable {
    /// A PDF operational flight plan — enters the OFP import pipeline.
    case pdf
    /// A Sunline saved-flight JSON document — a flight transfer, routed into the library.
    case savedFlight
    /// Neither. Surfaced to the user as an error, never guessed at.
    case unknown
}

/// Classifies an imported file by its content, so the picker can accept both a PDF and a
/// saved-flight JSON and still send each down the right path.
///
/// This is a *routing* decision, deliberately separate from validation: a saved flight
/// written by a newer app (an unsupported ``SavedFlight/schemaVersion``) still classifies
/// as ``FlightFileKind/savedFlight`` so that the real decoder rejects it *loudly* with the
/// version it saw, rather than the file being dismissed here as "unknown".
public enum FlightFileClassifier {

    /// Decide what `data` is. A PDF is recognised by its `%PDF-` signature; a saved flight
    /// by parsing as a JSON object that carries a numeric `schemaVersion` — the shape every
    /// ``SavedFlight`` has and a PDF never does.
    public static func classify(_ data: Data) -> FlightFileKind {
        if hasPDFSignature(data) { return .pdf }
        if looksLikeSavedFlight(data) { return .savedFlight }
        return .unknown
    }

    /// Whether `data` begins with the PDF signature. The `%PDF-` marker sits at the start of
    /// a conformant file; a few real-world PDFs prepend a byte-order mark or stray
    /// whitespace, so the first kilobyte is scanned rather than only byte zero. Reads only
    /// that prefix, so it stays cheap on a memory-mapped multi-megabyte document.
    public static func hasPDFSignature(_ data: Data) -> Bool {
        data.prefix(1024).range(of: Data("%PDF-".utf8)) != nil
    }

    /// Whether `data` parses as a JSON object with a numeric `schemaVersion`. A cheap
    /// structural probe — the authoritative check is the full ``SavedFlight`` decode, which
    /// enforces the supported version and every field.
    public static func looksLikeSavedFlight(_ data: Data) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        else { return false }
        return object["schemaVersion"] is NSNumber
    }
}
