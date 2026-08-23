import Foundation

/// Classifies an OFP airway-column token as a published **procedure** (a SID or
/// STAR) versus a straight leg (DCT, an enroute airway, or a computed-point marker).
///
/// Why it matters for dead reckoning: a SID/STAR is a *curved* published track, so
/// the OFP's printed track and distance for that row do not describe a great-circle
/// leg. Dead-reckoning a fix across such a leg lands it at ``DerivedConfidence/low``.
/// This is far more consequential on short-haul OFPs — mostly SID and STAR — than on
/// a transatlantic flight like LX19, which is almost all DCT and oceanic airway.
///
/// The discriminator is measured against the ICAO designator shapes, not guessed:
/// a **procedure** designator is a navaid/fix name (≥2 letters) + a single version
/// **digit** + an optional route letter (`EWR5`, `BLM3G`, `SID1A`). An **airway**
/// carries a 1–2 letter prefix + a **multi-digit** number (`N217B`, `UL612`, `L612`)
/// — the digit count is the separator. Verified on the LX19 airway column: `EWR5`
/// and `BLM3G` classify as procedures; `DCT`, `N217B`, `UL612`, `ETOPS`, `NON-EXT`,
/// `TOC`, `TOD`, `TAXI`, and blank do not.
public enum OFPProcedureLeg {
    // Procedure designator: 2–5 leading letters, exactly one digit, optional trailing
    // letter — and nothing else. The single-digit requirement is what separates a
    // procedure version number from a multi-digit airway number.
    private static let pattern = #"^[A-Z]{2,5}\d[A-Z]?$"#

    /// Whether `airwayRaw` names a SID/STAR procedure leg. `nil`, blank, and any
    /// straight-leg token return `false`.
    public static func isProcedure(_ airwayRaw: String?) -> Bool {
        guard let raw = airwayRaw?.trimmingCharacters(in: .whitespaces), !raw.isEmpty else {
            return false
        }
        return raw.range(of: pattern, options: .regularExpression) != nil
    }
}
