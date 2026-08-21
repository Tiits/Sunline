import Foundation
import SunlineCore
import Testing

@testable import SunlineImport

/// Extraction test for the PDFKit layer. It needs the real OFP, which is
/// **Classification: Internal** and never committed; the test therefore **skips
/// cleanly** when the PDF is absent (so CI stays green) and, when present,
/// proves that extraction + whitelist redaction reproduce the committed
/// positioned-text fixture the parsing tests run off.
///
/// The local PDF is expected at the gitignored `Fixtures/local/LX19_OFP.pdf`.
/// To regenerate the committed fixture after an intentional change to the
/// extractor or redactor, run with `OFP_REGEN=1`.
@Suite("OFP extraction")
struct PDFExtractionTests {

    /// Repo root, derived from this file's location:
    /// `<root>/Packages/SunlineImport/Tests/SunlineImportTests/PDFExtractionTests.swift`.
    private static let repoRoot: URL = URL(fileURLWithPath: #filePath)
        .deletingLastPathComponent()  // SunlineImportTests
        .deletingLastPathComponent()  // Tests
        .deletingLastPathComponent()  // SunlineImport
        .deletingLastPathComponent()  // Packages
        .deletingLastPathComponent()  // repo root

    private static let localPDF =
        repoRoot
        .appendingPathComponent("Fixtures/local/LX19_OFP.pdf")

    private static let committedFixture =
        repoRoot
        .appendingPathComponent(
            "Packages/SunlineCore/Tests/SunlineCoreTests/Fixtures/lx19_ofp.postext.json")

    private static var pdfIsPresent: Bool {
        FileManager.default.fileExists(atPath: localPDF.path)
    }

    /// The single canonical encoding used to both generate and verify the
    /// committed fixture, so byte-comparison is meaningful.
    private static func canonicalJSON(_ document: PositionedDocument) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        var data = try encoder.encode(document)
        data.append(0x0A)
        return data
    }

    @Test(
        "Extraction + redaction reproduce the committed fixture",
        .enabled(if: pdfIsPresent, "no local OFP PDF present — extraction test skipped"))
    func reproducesCommittedFixture() throws {
        let extracted = try PDFPositionedTextExtractor.extract(pdfAt: Self.localPDF)
        let redacted = OFPFixtureRedaction.redactedForFixture(extracted)
        let produced = try Self.canonicalJSON(redacted)

        if ProcessInfo.processInfo.environment["OFP_REGEN"] != nil {
            try produced.write(to: Self.committedFixture)
            print(
                "regenerated \(Self.committedFixture.lastPathComponent) (\(produced.count) bytes)")
            return
        }

        let committed = try Data(contentsOf: Self.committedFixture)
        #expect(
            produced == committed,
            "extractor output differs from the committed fixture; if intended, rerun with OFP_REGEN=1"
        )
    }

    @Test(
        "The regenerated fixture round-trips through the pure parser and stays clean",
        .enabled(if: pdfIsPresent, "no local OFP PDF present — extraction test skipped"))
    func extractionParsesAndRedacts() throws {
        let extracted = try PDFPositionedTextExtractor.extract(pdfAt: Self.localPDF)
        let redacted = OFPFixtureRedaction.redactedForFixture(extracted)
        // Redaction did not break the table: still 39 Main Route rows.
        let parsed = try OFPParser.parse(redacted)
        #expect(parsed.waypoints.count == 39)
        // And redaction dropped the sensitive tokens before anything is committed.
        let text = String(data: try Self.canonicalJSON(redacted), encoding: .utf8) ?? ""
        for token in ["TEL", "REG/", "PBN/"] { #expect(!text.contains(token)) }
        #expect(text.range(of: #"HB-[A-Z]{3}"#, options: .regularExpression) == nil)
    }
}
