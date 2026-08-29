import Foundation
import Testing

@testable import SunlineCore

/// Covers the waypoint-edit decision that used to live in the app layer's `buildEdited()`,
/// where four defects landed with no test to catch them. The recurring shape is a field the
/// crew never touched being re-detected as an edit — most sharply, a dead-reckoned coordinate
/// promoted to `.userEntered` (and rewritten at reduced precision) by a pure time edit.
@Suite("WaypointEdit")
struct WaypointEditTests {
    /// A cruise waypoint carrying a **full-precision** dead-reckoned coordinate — more decimals
    /// than the editor's display format — so any truncation on save is visible. Provenance is
    /// deliberately mixed (coordinate `.derived`) so a spurious write to any field shows up.
    private static func deadReckonedWaypoint(
        provenance: WaypointProvenance = WaypointProvenance(
            identifier: .imported, coordinate: .derived, elapsed: .imported, vertical: .imported,
            legDistance: .imported)
    ) -> Waypoint {
        Waypoint(
            identifier: "BRADD",
            coordinate: Coordinate(latitude: 51.234_567_89, longitude: -0.987_654_32),
            elapsed: 3_600,
            vertical: .level(370),
            derivedConfidence: .high,
            provenance: provenance)
    }

    /// The value an untouched editor field re-parses to: the stored coordinate rendered at the
    /// display precision and read back, exactly as the view seeds it and the crew leaves it.
    /// Built here from the same `String(format:)` round-trip the view uses (not via the type
    /// under test), so the tests reproduce the real untouched-field input independently.
    private static func asDisplayed(_ coordinate: Coordinate) -> Coordinate {
        func rounded(_ value: Double) -> Double {
            Double(String(format: "%.\(WaypointEdit.coordinateDisplayDecimals)f", value))!
        }
        return Coordinate(
            latitude: rounded(coordinate.latitude), longitude: rounded(coordinate.longitude))
    }

    @Test("A time-only edit leaves the coordinate value and provenance untouched")
    func timeOnlyEditKeepsCoordinateExactly() {
        let original = Self.deadReckonedWaypoint()
        let untouched = Self.asDisplayed(original.coordinate!)
        // Precondition of the whole test: the stored coordinate really does carry more
        // precision than the display, so a re-parse of the field would differ from the store.
        #expect(original.coordinate! != untouched)

        let edited = WaypointEdit(
            original: original,
            intendedElapsed: original.elapsed + 300,
            intendedLevel: 370,  // the shown level, unchanged
            intendedCoordinate: untouched  // the shown coordinate, unchanged
        ).applied()

        #expect(edited.elapsed == original.elapsed + 300)
        #expect(edited.provenance.elapsed == .userEntered)
        // The coordinate keeps its full-precision value — not the 4-decimal display seed — and
        // its `.derived` provenance. This is the exact regression the move exists to prevent.
        #expect(edited.coordinate == original.coordinate)
        #expect(edited.coordinate!.latitude == original.coordinate!.latitude)
        #expect(edited.coordinate!.longitude == original.coordinate!.longitude)
        #expect(edited.provenance.coordinate == .derived)
    }

    @Test("A genuine coordinate edit sets the new value and marks it user-entered")
    func coordinateEditSetsUserEntered() {
        let original = Self.deadReckonedWaypoint()
        let entered = Coordinate(latitude: 52.0, longitude: 1.0)

        let edited = WaypointEdit(
            original: original,
            intendedElapsed: original.elapsed,
            intendedLevel: 370,
            intendedCoordinate: entered
        ).applied()

        #expect(edited.coordinate == entered)
        #expect(edited.provenance.coordinate == .userEntered)
        // Nothing else moved.
        #expect(edited.elapsed == original.elapsed)
        #expect(edited.provenance.elapsed == .imported)
        #expect(edited.vertical == original.vertical)
        #expect(edited.provenance.vertical == .imported)
    }

    @Test("A flight-level-only edit touches neither time nor coordinate")
    func levelOnlyEditLeavesTimeAndCoordinate() {
        let original = Self.deadReckonedWaypoint()
        let untouched = Self.asDisplayed(original.coordinate!)

        let edited = WaypointEdit(
            original: original,
            intendedElapsed: original.elapsed,
            intendedLevel: 380,  // raised one notch
            intendedCoordinate: untouched
        ).applied()

        #expect(edited.vertical == .level(380))
        #expect(edited.provenance.vertical == .userEntered)
        // Time and coordinate — value and provenance — unchanged.
        #expect(edited.elapsed == original.elapsed)
        #expect(edited.provenance.elapsed == .imported)
        #expect(edited.coordinate == original.coordinate)
        #expect(edited.provenance.coordinate == .derived)
    }

    @Test("Setting every field to its current value registers as no change")
    func settingCurrentValuesIsNoChange() {
        let original = Self.deadReckonedWaypoint()
        let untouched = Self.asDisplayed(original.coordinate!)

        let edited = WaypointEdit(
            original: original,
            intendedElapsed: original.elapsed,  // same time
            intendedLevel: 370,  // same level
            intendedCoordinate: untouched  // same coordinate, at display precision
        ).applied()

        // Whole-value equality: every field, provenance included, and the full-precision
        // coordinate all survive a save that changed nothing.
        #expect(edited == original)
    }

    @Test("Editing one field leaves every other field's provenance untouched")
    func perFieldProvenanceIsIndependent() {
        // A distinct provenance on each field, so any field the edit shouldn't touch is caught
        // if it moves. `legDistance` starts `.userEntered` — an edit here must never alter it.
        let provenance = WaypointProvenance(
            identifier: .imported, coordinate: .derived, elapsed: .imported, vertical: .imported,
            legDistance: .userEntered)
        let original = Self.deadReckonedWaypoint(provenance: provenance)
        let untouched = Self.asDisplayed(original.coordinate!)

        // Time only.
        let timeEdited = WaypointEdit(
            original: original, intendedElapsed: original.elapsed + 60, intendedLevel: 370,
            intendedCoordinate: untouched
        ).applied()
        #expect(timeEdited.provenance.elapsed == .userEntered)
        #expect(timeEdited.provenance.coordinate == .derived)
        #expect(timeEdited.provenance.vertical == .imported)
        #expect(timeEdited.provenance.identifier == .imported)
        #expect(timeEdited.provenance.legDistance == .userEntered)

        // Coordinate only.
        let coordEdited = WaypointEdit(
            original: original, intendedElapsed: original.elapsed, intendedLevel: 370,
            intendedCoordinate: Coordinate(latitude: 10, longitude: 20)
        ).applied()
        #expect(coordEdited.provenance.coordinate == .userEntered)
        #expect(coordEdited.provenance.elapsed == .imported)
        #expect(coordEdited.provenance.vertical == .imported)
        #expect(coordEdited.provenance.legDistance == .userEntered)

        // Level only.
        let levelEdited = WaypointEdit(
            original: original, intendedElapsed: original.elapsed, intendedLevel: 390,
            intendedCoordinate: untouched
        ).applied()
        #expect(levelEdited.provenance.vertical == .userEntered)
        #expect(levelEdited.provenance.elapsed == .imported)
        #expect(levelEdited.provenance.coordinate == .derived)
        #expect(levelEdited.provenance.legDistance == .userEntered)
    }

    @Test("An unresolved waypoint takes on an entered coordinate as user-entered")
    func enteringACoordinateResolvesAnUnresolvedFix() {
        // No stored coordinate: the seed is nil, so any entered value is a change that resolves
        // the fix — the coordinate branch must fire even though nothing was "different".
        var original = Self.deadReckonedWaypoint()
        original.coordinate = nil
        original.provenance.coordinate = .imported
        let entered = Coordinate(latitude: 40.0, longitude: -70.0)

        let edited = WaypointEdit(
            original: original,
            intendedElapsed: original.elapsed,
            intendedLevel: 370,
            intendedCoordinate: entered
        ).applied()

        #expect(edited.coordinate == entered)
        #expect(edited.provenance.coordinate == .userEntered)
    }
}
