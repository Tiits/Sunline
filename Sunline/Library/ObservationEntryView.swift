import SunlineCore
import SwiftUI

/// "I saw this" — recording a crew observation of a solar event against the computed
/// time. Built for a cockpit: the time is set by large stepper buttons (no keyboard),
/// one-handed, and the running delta against the computed time — the whole point of the
/// exercise — is the screen's centrepiece. Only the optional note needs the keyboard.
///
/// A delta is only meaningful against the *actual* takeoff. When the flight is still on an
/// OFP-base placeholder anchor, the sheet says so and offers to set the real takeoff right
/// here — the crew knows the number at the moment they log the crossing — recomputing the
/// delta live as they do.
struct ObservationEntryView: View {
    let kind: ObservationKind
    /// Takeoff — retained for context; the default now comes from ``defaultObservedTime``.
    let startTime: Date
    /// An observation already recorded against this event, if editing one.
    let existing: FlightObservation?
    /// The takeoff source the flight is currently anchored to. When not `.manual`, the
    /// sheet flags the anchor and offers to set the actual takeoff.
    let anchorSource: TakeoffSource
    /// The flight's current takeoff, the starting point for "set actual takeoff".
    let currentTakeoff: Date
    /// Preview of the event's computed time at a hypothetical takeoff, so the delta stays
    /// honest before anything is committed: `(candidateTakeoff, observedTime) -> time?`.
    let projectedComputedTime: (Date, Date) -> Date?
    /// Commit the observed time, note (trimmed, `nil` when blank), and — if the crew set
    /// the actual takeoff here — the takeoff to re-anchor to (`.manual`), else `nil`.
    let onCommit: (Date, String?, Date?) -> Void
    /// Remove the existing observation, present only when editing one.
    let onDelete: (() -> Void)?

    @State private var observedTime: Date
    @State private var computedTime: Date?
    @State private var note: String
    @State private var settingTakeoff = false
    @State private var actualTakeoff: Date
    @Environment(\.dismiss) private var dismiss

    private static let utc = TimeZone(identifier: "UTC")!
    /// Within this of the computed time, "now" is assumed to be a live observation.
    private static let nearEventWindow: TimeInterval = 3600  // one hour either side

    init(
        kind: ObservationKind,
        computedTime: Date?,
        startTime: Date,
        existing: FlightObservation?,
        anchorSource: TakeoffSource,
        currentTakeoff: Date,
        projectedComputedTime: @escaping (Date, Date) -> Date?,
        onCommit: @escaping (Date, String?, Date?) -> Void,
        onDelete: (() -> Void)?
    ) {
        self.kind = kind
        self.startTime = startTime
        self.existing = existing
        self.anchorSource = anchorSource
        self.currentTakeoff = currentTakeoff
        self.projectedComputedTime = projectedComputedTime
        self.onCommit = onCommit
        self.onDelete = onDelete
        _observedTime = State(
            initialValue: Self.defaultObservedTime(
                existing: existing, computedTime: computedTime, now: Date()))
        _computedTime = State(initialValue: computedTime)
        _note = State(initialValue: existing?.note ?? "")
        _actualTakeoff = State(initialValue: currentTakeoff)
    }

    /// The observed time to start from.
    ///
    /// Editing keeps the recorded time. For a **new** observation, default to *now* when
    /// the sheet is opened near the event — within an hour either side of the computed
    /// time — so the natural cockpit action (tap when you see it) records the real delta
    /// rather than a plausible-looking exact zero that may just mean "didn't adjust". Long
    /// after the fact, fall back to the computed time, where the crew is genuinely
    /// reconstructing from memory and will adjust. With no computed time to judge against,
    /// assume a live observation and use now.
    static func defaultObservedTime(
        existing: FlightObservation?, computedTime: Date?, now: Date
    ) -> Date {
        if let existing { return existing.observedTime }
        guard let computedTime else { return now }
        return abs(now.timeIntervalSince(computedTime)) <= nearEventWindow ? now : computedTime
    }

    /// Observed − computed, or `nil` when there is no computed time.
    private var delta: TimeInterval? {
        computedTime.map { observedTime.timeIntervalSince($0) }
    }

    private var title: String { kind == .sunrise ? "Sunrise" : "Sunset" }
    private var icon: String { kind == .sunrise ? "sunrise.fill" : "sunset.fill" }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 24) {
                    computedHeader
                    observedBlock
                    deltaBlock
                    anchorSection
                    steppers
                    resetButton
                    noteField
                    if onDelete != nil { deleteButton }
                }
                .padding()
                .frame(maxWidth: 520)
                .frame(maxWidth: .infinity)
            }
            .navigationTitle("I Saw This")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        onCommit(observedTime, note, settingTakeoff ? actualTakeoff : nil)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                }
            }
        }
    }

    // MARK: - Header

    private var computedHeader: some View {
        VStack(spacing: 4) {
            Label(title, systemImage: icon)
                .font(.headline)
                .foregroundStyle(.tint)
            if let computedTime {
                Text("Computed \(TimelineFormat.zulu(computedTime))")
                    .font(.subheadline.monospacedDigit())
                    .foregroundStyle(.secondary)
            } else {
                Text("Computed time indeterminable")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Observed time

    private var observedBlock: some View {
        VStack(spacing: 4) {
            Text("Observed")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .textCase(.uppercase)
            Text(TimelineFormat.zulu(observedTime))
                .font(.system(size: 46, weight: .semibold, design: .rounded))
                .monospacedDigit()
                .minimumScaleFactor(0.6)
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity)
    }

    // MARK: - Delta (the centrepiece)

    @ViewBuilder private var deltaBlock: some View {
        if let delta {
            VStack(spacing: 2) {
                Text(TimelineFormat.signedDelta(delta))
                    .font(.system(.largeTitle, design: .rounded).weight(.bold))
                    .monospacedDigit()
                Text(deltaCaption(delta))
                    .font(.footnote)
            }
            .foregroundStyle(.tint)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity)
            .background(.tint.opacity(0.12), in: .rect(cornerRadius: 16))
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Difference from computed: \(deltaAccessibility(delta))")
        } else {
            Text("No computed time to compare against")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity)
        }
    }

    private func deltaCaption(_ delta: TimeInterval) -> String {
        if abs(delta) < 0.5 { return "exactly as computed" }
        return delta > 0 ? "later than computed" : "earlier than computed"
    }

    private func deltaAccessibility(_ delta: TimeInterval) -> String {
        if abs(delta) < 0.5 { return "none, exactly as computed" }
        let magnitude = TimelineFormat.signedDelta(abs(delta)).dropFirst()  // strip the "+"
        return delta > 0 ? "\(magnitude) later" : "\(magnitude) earlier"
    }

    // MARK: - Anchor (only when not the actual takeoff)

    @ViewBuilder private var anchorSection: some View {
        if anchorSource != .manual {
            VStack(alignment: .leading, spacing: 10) {
                Label {
                    Text(
                        "Anchored to the \(FlightSummary.takeoffSourceName(anchorSource)) takeoff, "
                            + "not the actual one — set it for a usable data point."
                    )
                } icon: {
                    Image(systemName: "exclamationmark.triangle")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)

                if settingTakeoff {
                    DatePicker(
                        "Actual takeoff", selection: $actualTakeoff,
                        displayedComponents: [.date, .hourAndMinute]
                    )
                    .environment(\.timeZone, Self.utc)
                    .onChange(of: actualTakeoff) { _, newValue in
                        computedTime = projectedComputedTime(newValue, observedTime)
                    }
                } else {
                    Button {
                        settingTakeoff = true
                        computedTime = projectedComputedTime(actualTakeoff, observedTime)
                    } label: {
                        Label("Set actual takeoff", systemImage: "airplane.departure")
                            .frame(maxWidth: .infinity, minHeight: 44)
                    }
                    .buttonStyle(.bordered)
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 12))
        }
    }

    // MARK: - Steppers (no keyboard)

    private var steppers: some View {
        Grid(horizontalSpacing: 12, verticalSpacing: 12) {
            GridRow {
                adjust(-60, "1 min", "minus")
                adjust(60, "1 min", "plus")
            }
            GridRow {
                adjust(-10, "10 sec", "minus")
                adjust(10, "10 sec", "plus")
            }
            GridRow {
                adjust(-1, "1 sec", "minus")
                adjust(1, "1 sec", "plus")
            }
        }
    }

    private func adjust(_ seconds: TimeInterval, _ label: String, _ direction: String) -> some View
    {
        Button {
            observedTime.addTimeInterval(seconds)
        } label: {
            Label {
                Text(label).monospacedDigit()
            } icon: {
                Image(systemName: direction)
            }
            .font(.title3.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 58)
        }
        .buttonStyle(.bordered)
        .accessibilityLabel("\(direction == "minus" ? "Subtract" : "Add") \(label)")
    }

    private var resetButton: some View {
        Button {
            observedTime = computedTime ?? startTime
        } label: {
            Label("Reset to computed", systemImage: "arrow.uturn.backward")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .tint(.secondary)
        .disabled(delta.map { abs($0) < 0.5 } ?? true)
    }

    // MARK: - Note (the only keyboard field)

    private var noteField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Note (optional)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            TextField("e.g. hazy horizon, first limb", text: $note, axis: .vertical)
                .lineLimit(1...3)
                .textFieldStyle(.roundedBorder)
        }
    }

    // MARK: - Delete (editing only)

    private var deleteButton: some View {
        Button(role: .destructive) {
            onDelete?()
            dismiss()
        } label: {
            Label("Delete Observation", systemImage: "trash")
                .frame(maxWidth: .infinity, minHeight: 44)
        }
        .buttonStyle(.bordered)
        .padding(.top, 4)
    }
}
