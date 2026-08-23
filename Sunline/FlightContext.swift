import Foundation
import SunlineCore

/// Everything the detail screen needs to open a flight, from whichever of the three
/// sources it came: the bundled sample, a fresh import, or a saved library record.
///
/// `basePlan` carries its own anchor (the takeoff); the view model re-anchors it as the
/// crew changes the takeoff. `candidateTakeoffs` and `source` are present for imported
/// and saved flights and empty/`nil` for the sample. `storedReport` is set only for a
/// saved flight, so the detail can confirm the recompute reproduces it.
struct FlightContext {
    var basePlan: FlightPlan
    var takeoffSource: TakeoffSource
    var candidateTakeoffs: [SuggestedTakeoff]
    var source: FlightPlanSource?
    var storedReport: SolarEventReport?
    var isSample: Bool
    var savedID: UUID?
    /// When the record was first written (saved flights only) — preserved across
    /// observation edits so the flight's save time is stable.
    var savedAt: Date?
    /// Crew observations already recorded against this flight (saved flights only).
    var observations: [FlightObservation]
    var importMilliseconds: Double?

    /// The bundled LX19 sample — a starting point, clearly not imported.
    static func sample(_ plan: FlightPlan) -> FlightContext {
        FlightContext(
            basePlan: plan, takeoffSource: .sample, candidateTakeoffs: [], source: nil,
            storedReport: nil, isSample: true, savedID: nil, savedAt: nil,
            observations: [], importMilliseconds: nil)
    }

    /// A freshly imported, not-yet-saved flight.
    init(imported: ImportedFlight) {
        self.basePlan = imported.plan
        self.takeoffSource = imported.defaultTakeoffSource
        self.candidateTakeoffs = imported.candidateTakeoffs
        self.source = imported.source
        self.storedReport = nil
        self.isSample = false
        self.savedID = nil
        self.savedAt = nil
        self.observations = []
        self.importMilliseconds = imported.importMilliseconds
    }

    /// A flight loaded from the library.
    init(saved: SavedFlight) {
        self.basePlan = saved.plan
        self.takeoffSource = saved.takeoffSource
        self.candidateTakeoffs = saved.candidateTakeoffs
        self.source = saved.source
        self.storedReport = saved.report
        self.isSample = false
        self.savedID = saved.id
        self.savedAt = saved.savedAt
        self.observations = saved.observations
        self.importMilliseconds = nil
    }

    private init(
        basePlan: FlightPlan, takeoffSource: TakeoffSource,
        candidateTakeoffs: [SuggestedTakeoff], source: FlightPlanSource?,
        storedReport: SolarEventReport?, isSample: Bool, savedID: UUID?,
        savedAt: Date?, observations: [FlightObservation],
        importMilliseconds: Double?
    ) {
        self.basePlan = basePlan
        self.takeoffSource = takeoffSource
        self.candidateTakeoffs = candidateTakeoffs
        self.source = source
        self.storedReport = storedReport
        self.isSample = isSample
        self.savedID = savedID
        self.savedAt = savedAt
        self.observations = observations
        self.importMilliseconds = importMilliseconds
    }
}
