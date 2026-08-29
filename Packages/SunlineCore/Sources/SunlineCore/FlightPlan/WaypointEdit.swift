import Foundation

/// Turns the crew's intended values for one waypoint into the edited ``Waypoint``, marking
/// exactly the fields they changed as ``Provenance/userEntered`` and leaving every untouched
/// field — its value *and* its provenance — as it was.
///
/// ## Why this is domain logic, not view logic
///
/// "Which fields did the crew actually change, and what provenance does that imply" is a
/// domain decision, and a subtly conditioned one (see
/// [[surface-uncertainty-no-silent-drops]]): a stored coordinate can carry more precision
/// than the editor shows, so a field the crew never touched must not be re-detected as an
/// edit and promoted to `.userEntered`. That decision used to live in a SwiftUI view's
/// `buildEdited()`, where no test could reach it — and it regressed there (a pure time edit
/// flipping a dead-reckoned coordinate to `.userEntered`). It lives here now, beside
/// ``FlightPlan/replacingWaypoint(id:with:)`` and
/// ``FlightPlan/permittedElapsedBounds(forWaypointID:resolved:)``, which are in the core for
/// the same reason. The view keeps text formatting, parsing and presentation; it hands this
/// type values and takes back the decided waypoint.
///
/// ## The coordinate-precision landmine
///
/// The editor renders a coordinate at ``coordinateDisplayDecimals`` decimal places, so an
/// untouched field re-parses to that rounded value, not to the full-precision double the
/// waypoint stores (a dead-reckoned fix is a raw double). Comparing the crew's value against
/// the *raw* stored coordinate would therefore report a change on every save purely from
/// display rounding — a ~11 m rewrite of a value nobody edited, and a silent promotion of a
/// derived fix to user-entered. So the change is measured against the stored coordinate
/// **rounded to the display precision** (``displaySeed(of:)``), and when the field is
/// unchanged the *original, full-precision* coordinate is returned untouched — never a
/// re-parse of the editor's own display string.
public struct WaypointEdit {
    /// Decimal places of latitude/longitude the editor shows, and therefore the resolution at
    /// which a coordinate change is measured. The one definition of that precision: the view
    /// formats its fields to the same width, so an untouched field round-trips to exactly the
    /// seed this type compares against.
    public static let coordinateDisplayDecimals = 4

    /// The waypoint as it stands before the edit — the source of every untouched field's
    /// value and provenance.
    public let original: Waypoint

    /// The elapsed time the crew intends, in seconds from the plan anchor.
    public let intendedElapsed: TimeInterval

    /// The flight level the crew intends, or `nil` when the waypoint has no editable level
    /// (only a `.level` waypoint's vertical is editable — a ground/climb/descent state is
    /// left alone).
    public let intendedLevel: Int?

    /// The coordinate the crew's fields describe — already parsed and range-validated by the
    /// view — or `nil` when the fields are blank or unparseable, in which case the coordinate
    /// is left exactly as it was (this editor never clears a coordinate).
    public let intendedCoordinate: Coordinate?

    public init(
        original: Waypoint,
        intendedElapsed: TimeInterval,
        intendedLevel: Int?,
        intendedCoordinate: Coordinate?
    ) {
        self.original = original
        self.intendedElapsed = intendedElapsed
        self.intendedLevel = intendedLevel
        self.intendedCoordinate = intendedCoordinate
    }

    /// The edited waypoint: each field the crew actually changed adopts the intended value and
    /// becomes ``Provenance/userEntered``; every other field keeps both its value and its
    /// provenance. Field detection is independent — changing one field never disturbs another.
    public func applied() -> Waypoint {
        var edited = original

        if intendedElapsed != original.elapsed {
            edited.elapsed = intendedElapsed
            edited.provenance.elapsed = .userEntered
        }

        if let level = intendedLevel, VerticalState.level(level) != original.vertical {
            edited.vertical = .level(level)
            edited.provenance.vertical = .userEntered
        }

        // Measure the coordinate change at display precision. A `nil` intended value (a blank
        // or unparseable field) leaves the coordinate untouched, as does a field that
        // re-parses to the rounded original. When unchanged we keep `original.coordinate` at
        // full precision — the seed is only a comparison baseline, never a value to store.
        let seed = Self.displaySeed(of: original.coordinate)
        if let intended = intendedCoordinate, intended != seed {
            edited.coordinate = intended
            edited.provenance.coordinate = .userEntered
        }

        return edited
    }

    /// A coordinate rounded to the editor's display precision — the value an untouched field
    /// re-parses to, and therefore the baseline a genuine edit is measured against. Rounded
    /// through the same decimal-string rendering the editor uses to seed its fields, so the
    /// two agree exactly. `nil` in, `nil` out: an unresolved waypoint has no seed, so any
    /// entered coordinate is a change that resolves it.
    static func displaySeed(of coordinate: Coordinate?) -> Coordinate? {
        guard let coordinate else { return nil }
        return Coordinate(
            latitude: displayRounded(coordinate.latitude),
            longitude: displayRounded(coordinate.longitude))
    }

    /// One degree value rounded to ``coordinateDisplayDecimals`` places via the decimal-string
    /// round-trip the editor renders with, so the seed matches an untouched field exactly.
    private static func displayRounded(_ value: Double) -> Double {
        Double(String(format: "%.\(coordinateDisplayDecimals)f", value)) ?? value
    }
}
