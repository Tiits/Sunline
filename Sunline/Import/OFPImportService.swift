import Foundation
import SunlineCore
import SunlineImport

/// The Sendable result of a successful import — everything the detail screen and a
/// future save need, and nothing that isn't `Sendable`, so it crosses back to the
/// main actor cleanly.
struct ImportedFlight: Sendable, Identifiable {
    let id = UUID()
    var plan: FlightPlan
    var report: SolarEventReport
    /// All three OFP time bases, retained as evidence (see ``SuggestedTakeoff``).
    var candidateTakeoffs: [SuggestedTakeoff]
    var source: FlightPlanSource
    var deadReckoning: DeadReckoningReport
    /// The base the plan was anchored to (scheduled by default).
    var defaultTakeoffSource: TakeoffSource
    /// Wall-clock cost of the whole pipeline, in milliseconds.
    var importMilliseconds: Double
}

/// Runs the existing OFP pipeline — extract, parse, reconcile, build, dead-reckon,
/// then find events — **off the main actor**.
///
/// Extraction (PDFKit selection geometry over the whole document) is heavier than the
/// ~31 ms solar compute and its cost on a real device is not yet known, so the work is
/// pushed to a background task; only the `Sendable` ``ImportedFlight`` returns to the
/// UI. Each stage maps its failure to an ``ImportFailure`` that names where it died.
enum OFPImportService {

    /// Import a PDF end to end. `filename` is used only for the source record and error
    /// context; the bytes are read from `pdfURL`.
    ///
    /// `nonisolated` throughout: the app target defaults to main-actor isolation, but
    /// this work must run off it — extraction is the reason the milestone exists.
    ///
    /// `preferredBase` is the OFP time base to anchor the takeoff from — the user's
    /// persisted default. It is honoured only when the OFP carries that base; otherwise the
    /// pipeline falls back to scheduled, then to whatever base is present (see `runPipeline`).
    nonisolated static func load(
        pdfURL: URL, filename: String, preferredBase: OFPTimeBaseKind = .scheduled
    ) async throws -> ImportedFlight {
        // Hold the security scope across the whole read (process-wide, so it is valid
        // from the background task that actually opens the file).
        let didAccess = pdfURL.startAccessingSecurityScopedResource()
        defer { if didAccess { pdfURL.stopAccessingSecurityScopedResource() } }
        return try await Task.detached(priority: .userInitiated) {
            try runPipeline(pdfURL: pdfURL, filename: filename, preferredBase: preferredBase)
        }.value
    }

    // MARK: - Pipeline

    nonisolated private static func runPipeline(
        pdfURL: URL, filename: String, preferredBase: OFPTimeBaseKind
    ) throws -> ImportedFlight {
        let clock = ContinuousClock()
        let start = clock.now

        // 1. Extraction — PDF → positioned text.
        let positioned: PositionedDocument
        do {
            positioned = try PDFPositionedTextExtractor.extract(pdfAt: pdfURL)
        } catch {
            throw ImportFailure(stage: .extraction, error: error, context: filename)
        }

        // 2. Table location + row parsing — positioned text → faithful raw rows.
        let raw: OFPRawDocument
        do {
            raw = try OFPParser.parse(positioned)
        } catch {
            throw ImportFailure(stage: .tableLocation, error: error, context: filename)
        }

        // 3. Reconciliation — decode oceanic points, resolve terminals, reclassify ground.
        //
        // An unresolvable arrival ICAO surfaces here as
        // `OFPReconcileError.arrivalAirportUnknown`. Eventually the UI should catch that
        // one case and offer hand-entry of the coordinate via `.userEntered` provenance
        // (the model already carries it) rather than failing the whole import.
        let reconciled: OFPReconciledDocument
        do {
            reconciled = try OFPReconciler().reconcile(raw, resolver: BundledAirportTable())
        } catch {
            throw ImportFailure(
                stage: .reconciliation, error: error,
                context: reconciliationContext(error, filename: filename))
        }

        // 4. Plan construction + dead reckoning.
        let candidates = OFPFlightPlanBuilder.suggestedTakeoffs(from: reconciled.header)
        // Anchor from the user's preferred base when the OFP carries it; otherwise fall back
        // to scheduled (the historical default), then to whatever base is present. The crew
        // can still switch bases on the flight screen in one tap.
        guard
            let anchorBase = candidates.first(where: { $0.base == preferredBase })
                ?? candidates.first(where: { $0.base == .scheduled })
                ?? candidates.first
        else {
            throw ImportFailure(
                stage: .planConstruction,
                detail: "the OFP header has no usable off-block time to anchor the flight",
                context: filename)
        }
        let plan: FlightPlan
        let deadReckoning: DeadReckoningReport
        do {
            let built = try OFPFlightPlanBuilder.deadReckonedFlightPlan(
                from: reconciled, takeoff: anchorBase.takeoff, name: reconciled.header.flightNumber)
            plan = built.plan
            deadReckoning = built.report
        } catch {
            throw ImportFailure(
                stage: .planConstruction, error: error,
                context: planConstructionContext(error, filename: filename))
        }

        let report = SolarEventFinder().report(for: plan)
        let elapsed = clock.now - start

        return ImportedFlight(
            plan: plan,
            report: report,
            candidateTakeoffs: candidates,
            source: FlightPlanSource(header: reconciled.header, sourceFilename: filename),
            deadReckoning: deadReckoning,
            defaultTakeoffSource: TakeoffSource(base: anchorBase.base),
            importMilliseconds: elapsed.milliseconds)
    }

    /// Pull the locating token out of a reconciliation error — the designator or ICAO
    /// the error is about — so a failure screenshot is actionable without the document.
    nonisolated private static func reconciliationContext(_ error: Error, filename: String)
        -> String
    {
        guard let error = error as? OFPReconcileError else { return filename }
        switch error {
        case .arrivalAirportUnknown(let icao):
            return "arrival ICAO \(icao) — offer hand-entry (\(filename))"
        case .oceanicLegMismatch(let designator, let from, _, _):
            return "oceanic \(from)→\(designator) (\(filename))"
        case .oceanicDigitMismatch(let abbreviation, let designator):
            return "designator \(abbreviation) vs \(designator) (\(filename))"
        case .oceanicCountMismatch, .missingDepartureCoordinate, .missingArrivalICAO:
            return filename
        }
    }

    /// Pull the offending waypoint and its shift out of a coincident-time-spread
    /// invariant failure, so a plan-construction screenshot is actionable without the
    /// document. Other plan-construction errors carry no such token.
    nonisolated private static func planConstructionContext(_ error: Error, filename: String)
        -> String
    {
        guard let error = error as? CoincidentTimeSpreadError else { return filename }
        switch error {
        case .movedOutsideRoundingWindow(let identifier, let shiftSeconds):
            return
                "waypoint \(identifier) shifted "
                + String(format: "%.1f", shiftSeconds) + " s (\(filename))"
        }
    }
}
