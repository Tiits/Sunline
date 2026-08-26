import SunlineCore
import SwiftUI

/// Edit one waypoint: its elapsed time (the important one), its flight level, and — behind
/// a disclosure — its coordinate. Built for the cockpit: time and level move by large
/// stepper buttons, no keyboard, and the time steppers are clamped to the range the plan's
/// ordering rules allow, with that range spelled out so an impossible time is prevented
/// rather than rejected after the fact.
///
/// Every commit runs through ``FlightReportModel/commitWaypointEdit(id:to:shiftLater:)`` —
/// the one validating path — and, when the time changed, first offers to carry every later
/// waypoint along by the same amount (the usual "we ran late from here on" case).
struct WaypointEditorView: View {
    let model: FlightReportModel
    let waypoint: Waypoint

    /// The coordinate the text fields were seeded with — a 4-decimal rendering of `waypoint`'s
    /// stored coordinate. An untouched field re-parses back to exactly this, which is how we
    /// tell "the crew retyped the coordinate" from "the crew never opened the disclosure": see
    /// ``buildEdited()``. Set once in `init`.
    private let seedCoordinate: Coordinate?

    @State private var draftElapsed: TimeInterval
    @State private var draftLevel: Int?
    @State private var latitudeText: String
    @State private var longitudeText: String
    @State private var showingCoordinate = false
    @State private var confirmingShift = false
    @State private var errorMessage: String?
    @Environment(\.dismiss) private var dismiss

    private static let utc = TimeZone(identifier: "UTC")!
    /// Flight levels the stepper will not leave — well outside any airway assignment.
    private static let levelRange = 10...450

    init(model: FlightReportModel, waypoint: Waypoint) {
        self.model = model
        self.waypoint = waypoint
        _draftElapsed = State(initialValue: waypoint.elapsed)
        if case .level(let flightLevel) = waypoint.vertical {
            _draftLevel = State(initialValue: flightLevel)
        } else {
            _draftLevel = State(initialValue: nil)
        }
        let latitudeSeed = waypoint.coordinate.map { String(format: "%.4f", $0.latitude) } ?? ""
        let longitudeSeed = waypoint.coordinate.map { String(format: "%.4f", $0.longitude) } ?? ""
        _latitudeText = State(initialValue: latitudeSeed)
        _longitudeText = State(initialValue: longitudeSeed)
        // Remember the seeded value at its displayed (4-decimal) precision. A dead-reckoned
        // (.derived) fix carries a full-precision double, so comparing a re-parse of the fields
        // against the raw stored coordinate would always differ and silently promote the
        // position to .userEntered on any save — see [[surface-uncertainty-no-silent-drops]].
        seedCoordinate = Self.coordinate(latitude: latitudeSeed, longitude: longitudeSeed)
    }

    var body: some View {
        Form {
            timeSection
            levelSection
            coordinateSection
        }
        .navigationTitle(waypoint.id)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { save() }
                    .fontWeight(.semibold)
                    .disabled(!hasChanges)
            }
        }
        .modifier(
            ShiftLaterConfirmation(
                isPresented: $confirmingShift,
                message: shiftPromptMessage,
                shiftLater: { commit(shiftLater: true) },
                justThis: { commit(shiftLater: false) })
        )
        .alert(
            "Can’t use that value",
            isPresented: Binding(
                get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })
        ) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(errorMessage ?? "")
        }
    }

    // MARK: - Time (primary, no keyboard)

    private var utc: Date { model.planAnchor.addingTimeInterval(draftElapsed) }

    private var timeSection: some View {
        Section {
            VStack(spacing: 4) {
                Text(TimelineFormat.zulu(utc))
                    .font(.system(size: 44, weight: .semibold, design: .rounded))
                    .monospacedDigit()
                    .minimumScaleFactor(0.6)
                    .lineLimit(1)
                Text("\(TimelineFormat.elapsed(draftElapsed)) since takeoff")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
                if draftElapsed != waypoint.elapsed {
                    Text(
                        "was \(TimelineFormat.zulu(originalUTC)) "
                            + "(\(TimelineFormat.signedDelta(draftElapsed - waypoint.elapsed)))"
                    )
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.tint)
                }
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)

            Grid(horizontalSpacing: 12, verticalSpacing: 10) {
                stepRow(300, "5 min")
                stepRow(60, "1 min")
                stepRow(10, "10 sec")
            }
        } header: {
            Text("Elapsed time")
        } footer: {
            Text(rangeText)
        }
    }

    private var originalUTC: Date { model.planAnchor.addingTimeInterval(waypoint.elapsed) }

    private func stepRow(_ seconds: TimeInterval, _ label: String) -> some View {
        GridRow {
            stepButton(-seconds, label, "minus")
            stepButton(seconds, label, "plus")
        }
    }

    private func stepButton(_ delta: TimeInterval, _ label: String, _ direction: String)
        -> some View
    {
        Button {
            step(delta)
        } label: {
            Label {
                Text(label).monospacedDigit()
            } icon: {
                Image(systemName: direction)
            }
            .font(.title3.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.bordered)
        .disabled(!canStep(delta))
        .accessibilityLabel("\(direction == "minus" ? "Subtract" : "Add") \(label)")
    }

    /// The permitted window, computed for the candidate's resolution *after* the edit —
    /// setting a coordinate can flip an unresolved fix to resolved and close a bound.
    private var bounds: FlightPlan.ElapsedBounds? {
        model.permittedElapsedBounds(for: waypoint.id, resolved: parsedCoordinate() != nil)
    }

    private func canStep(_ delta: TimeInterval) -> Bool {
        bounds?.contains(draftElapsed + delta) ?? true
    }

    private func step(_ delta: TimeInterval) {
        guard canStep(delta) else { return }
        draftElapsed += delta
    }

    /// The valid range, phrased for the crew rather than as a raw validation error.
    private var rangeText: String {
        guard let bounds else { return "" }
        let lower = bounds.lower.map {
            phrase(
                model.planAnchor.addingTimeInterval($0), after: true,
                inclusive: bounds.lowerInclusive)
        }
        let upper = bounds.upper.map {
            phrase(
                model.planAnchor.addingTimeInterval($0), after: false,
                inclusive: bounds.upperInclusive)
        }
        switch (lower, upper) {
        case let (l?, u?): return "Must be \(l) and \(u)."
        case let (l?, nil): return "Must be \(l)."
        case let (nil, u?): return "Must be \(u)."
        case (nil, nil): return ""
        }
    }

    private func phrase(_ date: Date, after: Bool, inclusive: Bool) -> String {
        let z = TimelineFormat.zulu(date)
        if after { return inclusive ? "at or after \(z)" : "after \(z)" }
        return inclusive ? "at or before \(z)" : "before \(z)"
    }

    // MARK: - Flight level (cruise only)

    @ViewBuilder private var levelSection: some View {
        Section {
            if draftLevel != nil {
                HStack {
                    Text(TimelineFormat.verticalLabel(.level(draftLevel!)))
                        .font(.system(.title, design: .rounded).weight(.semibold))
                        .monospacedDigit()
                    if draftLevel != originalLevel {
                        Text("was FL\(originalLevel ?? 0)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.tint)
                    }
                    Spacer()
                    HStack(spacing: 10) {
                        levelButton(-10)
                        levelButton(10)
                    }
                }
            } else {
                LabeledContent("Vertical", value: TimelineFormat.verticalLabel(waypoint.vertical))
            }
        } header: {
            Text("Flight level")
        } footer: {
            if draftLevel == nil {
                Text(
                    "Only a cruise waypoint's assigned level is editable — a ground, climb, or "
                        + "descent waypoint keeps its state.")
            }
        }
    }

    private var originalLevel: Int? {
        if case .level(let flightLevel) = waypoint.vertical { return flightLevel }
        return nil
    }

    private func levelButton(_ delta: Int) -> some View {
        Button {
            adjustLevel(delta)
        } label: {
            Image(systemName: delta < 0 ? "minus" : "plus")
                .font(.title3.weight(.semibold))
                .frame(width: 54, height: 44)
        }
        .buttonStyle(.bordered)
        .disabled(!canAdjustLevel(delta))
        .accessibilityLabel("\(delta < 0 ? "Lower" : "Raise") flight level by \(abs(delta))")
    }

    private func canAdjustLevel(_ delta: Int) -> Bool {
        guard let level = draftLevel else { return false }
        return Self.levelRange.contains(level + delta)
    }

    private func adjustLevel(_ delta: Int) {
        guard let level = draftLevel, canAdjustLevel(delta) else { return }
        draftLevel = level + delta
    }

    // MARK: - Coordinate (subordinate, behind a disclosure)

    private var coordinateSection: some View {
        Section {
            DisclosureGroup("Coordinate", isExpanded: $showingCoordinate) {
                LabeledContent("Latitude") {
                    TextField("degrees N+", text: $latitudeText)
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                }
                LabeledContent("Longitude") {
                    TextField("degrees E+", text: $longitudeText)
                        .keyboardType(.numbersAndPunctuation)
                        .multilineTextAlignment(.trailing)
                        .monospacedDigit()
                }
                if waypoint.coordinate == nil {
                    Text("This fix is unresolved — entering a coordinate resolves it.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
        } footer: {
            Text("The least likely thing to change in flight. Decimal degrees, N/E positive.")
        }
    }

    // MARK: - Commit

    /// The coordinate the fields describe, or `nil` if blank or unparseable/out of range.
    private func parsedCoordinate() -> Coordinate? {
        Self.coordinate(latitude: latitudeText, longitude: longitudeText)
    }

    /// Parse a latitude/longitude text pair into a valid ``Coordinate``, or `nil` if either
    /// field is blank, unparseable, or out of range. Shared by the live fields and the
    /// ``seedCoordinate`` baseline so the two are compared at identical precision.
    private static func coordinate(latitude: String, longitude: String) -> Coordinate? {
        let latText = latitude.trimmingCharacters(in: .whitespaces)
        let lonText = longitude.trimmingCharacters(in: .whitespaces)
        guard let lat = Double(latText), let lon = Double(lonText),
            (-90...90).contains(lat), (-180...180).contains(lon)
        else { return nil }
        return Coordinate(latitude: lat, longitude: lon)
    }

    /// The edited waypoint: only fields the crew actually changed become `.userEntered`.
    private func buildEdited() -> Waypoint {
        var edited = waypoint
        if draftElapsed != waypoint.elapsed {
            edited.elapsed = draftElapsed
            edited.provenance.elapsed = .userEntered
        }
        if let level = draftLevel, VerticalState.level(level) != waypoint.vertical {
            edited.vertical = .level(level)
            edited.provenance.vertical = .userEntered
        }
        // Compare against the seeded value, not `waypoint.coordinate`: an untouched field
        // re-parses to `seedCoordinate`, so only a coordinate the crew actually retyped counts
        // as an edit. Comparing against the raw stored coordinate would flip a dead-reckoned
        // fix to `.userEntered` on every save purely from the 4-decimal display rounding.
        if let coordinate = parsedCoordinate(), coordinate != seedCoordinate {
            edited.coordinate = coordinate
            edited.provenance.coordinate = .userEntered
        }
        return edited
    }

    private var hasChanges: Bool { buildEdited() != waypoint }

    private var timeChanged: Bool { draftElapsed != waypoint.elapsed }

    private func save() {
        // A time change with waypoints behind it: offer the bulk shift first.
        if timeChanged, !model.waypoints(after: waypoint.id).isEmpty {
            confirmingShift = true
        } else {
            commit(shiftLater: false)
        }
    }

    private func commit(shiftLater: Bool) {
        do {
            try model.commitWaypointEdit(id: waypoint.id, to: buildEdited(), shiftLater: shiftLater)
            dismiss()
        } catch let error as FlightPlanError {
            errorMessage = error.message
        } catch {
            errorMessage = String(describing: error)
        }
    }

    /// What the shift will do, shown before it happens: the count, the delta, and the
    /// arrival's resulting time as a concrete example.
    private var shiftPromptMessage: String {
        let delta = draftElapsed - waypoint.elapsed
        let later = model.waypoints(after: waypoint.id)
        var lines = [
            "Move the \(later.count) waypoint\(later.count == 1 ? "" : "s") after "
                + "\(waypoint.identifier) by \(TimelineFormat.signedDelta(delta)) as well?"
        ]
        if let arrival = later.last {
            let from = model.planAnchor.addingTimeInterval(arrival.elapsed)
            let to = from.addingTimeInterval(delta)
            lines.append(
                "\(arrival.identifier): \(TimelineFormat.zulu(from)) → \(TimelineFormat.zulu(to))")
        }
        lines.append("“Just this one” keeps a revised time for \(waypoint.identifier) alone.")
        return lines.joined(separator: "\n\n")
    }
}

/// The "shift later?" prompt, presented so it is reachable in every size class.
///
/// On iPhone (compact) this is the bottom action sheet the crew expects. On iPad — or any
/// regular horizontal size class — SwiftUI adapts a `confirmationDialog` to a popover, and
/// without a source anchor that popover renders clipped off the top screen edge with its
/// buttons unreachable, so a mid-route time edit could never be committed there. A centered
/// `alert` carries the identical choices and never clips, so we use it for regular width.
/// Both bind the same presentation state and run the same commit paths.
private struct ShiftLaterConfirmation: ViewModifier {
    @Binding var isPresented: Bool
    let message: String
    let shiftLater: () -> Void
    let justThis: () -> Void
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    @ViewBuilder func body(content: Content) -> some View {
        if horizontalSizeClass == .regular {
            content.alert("Shift later waypoints?", isPresented: $isPresented) {
                choices
            } message: {
                Text(message)
            }
        } else {
            content.confirmationDialog(
                "Shift later waypoints?", isPresented: $isPresented, titleVisibility: .visible
            ) {
                choices
            } message: {
                Text(message)
            }
        }
    }

    @ViewBuilder private var choices: some View {
        Button("Shift later too") { shiftLater() }
        Button("Just this one") { justThis() }
        Button("Cancel", role: .cancel) {}
    }
}
